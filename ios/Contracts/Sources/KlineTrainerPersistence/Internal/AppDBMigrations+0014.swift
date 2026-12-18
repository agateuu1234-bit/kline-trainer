import Foundation
@preconcurrency import GRDB

extension AppDBMigrations {

    static func migrate0014VersionedLedger(_ db: Database) throws {
        // 1. training_records：可加性版本列 + 严格类型/值域 CHECK + INSERT/UPDATE 触发器（零回填）
        try db.execute(sql: """
            ALTER TABLE training_records
            ADD COLUMN closing_cash REAL CHECK (
                closing_cash IS NULL OR (
                    typeof(closing_cash) IN ('real', 'integer')
                    AND closing_cash >= 0.0
                    AND closing_cash <= 1.7976931348623157e+308
                )
            );
            ALTER TABLE training_records
            ADD COLUMN writer_version INTEGER CHECK (
                writer_version IS NULL OR (
                    typeof(writer_version) = 'integer' AND writer_version = 1
                )
            );
            ALTER TABLE training_records
            ADD COLUMN epoch_revision INTEGER CHECK (
                epoch_revision IS NULL OR (
                    typeof(epoch_revision) = 'integer' AND epoch_revision >= 1
                )
            );
            ALTER TABLE training_records
            ADD COLUMN settlement_request_digest TEXT CHECK (
                settlement_request_digest IS NULL OR (
                    typeof(settlement_request_digest) = 'text'
                    AND length(settlement_request_digest) = 64
                    AND settlement_request_digest NOT GLOB '*[^0-9a-f]*'
                )
            );
            """)

        let invalidRecordCondition = """
            (NEW.closing_cash IS NULL) != (NEW.writer_version IS NULL)
            OR (
                NEW.writer_version IS NULL
                AND (NEW.epoch_revision IS NOT NULL OR NEW.settlement_request_digest IS NOT NULL)
            )
            OR (
                NEW.writer_version IS NOT NULL
                AND (
                    typeof(NEW.writer_version) != 'integer'
                    OR NEW.writer_version != 1
                    OR NEW.training_set_schema_version IS NOT 3
                    OR NEW.closing_cash IS NULL
                    OR typeof(NEW.closing_cash) NOT IN ('real', 'integer')
                    OR NEW.closing_cash < 0.0
                    OR NEW.closing_cash > 1.7976931348623157e+308
                    OR NEW.epoch_revision IS NULL
                    OR typeof(NEW.epoch_revision) != 'integer'
                    OR NEW.epoch_revision < 1
                    OR NEW.settlement_request_digest IS NULL
                    OR typeof(NEW.settlement_request_digest) != 'text'
                    OR length(NEW.settlement_request_digest) != 64
                    OR NEW.settlement_request_digest GLOB '*[^0-9a-f]*'
                    OR NEW.session_key IS NULL
                    OR typeof(NEW.session_key) != 'text'
                    OR length(trim(NEW.session_key)) = 0
                )
            )
            """
        try db.execute(sql: """
            CREATE TRIGGER IF NOT EXISTS trg_training_records_versioned_ledger_insert
            BEFORE INSERT ON training_records
            FOR EACH ROW
            WHEN \(invalidRecordCondition)
            BEGIN
                SELECT RAISE(ABORT, 'invalid_versioned_ledger_record');
            END;

            CREATE TRIGGER IF NOT EXISTS trg_training_records_versioned_ledger_update
            BEFORE UPDATE ON training_records
            FOR EACH ROW
            WHEN \(invalidRecordCondition)
            BEGIN
                SELECT RAISE(ABORT, 'invalid_versioned_ledger_record');
            END;
            """)

        // 2. pending_training：writer_version + 严格身份触发器
        try db.execute(sql: """
            ALTER TABLE pending_training
            ADD COLUMN writer_version INTEGER CHECK (
                writer_version IS NULL OR (
                    typeof(writer_version) = 'integer' AND writer_version = 1
                )
            );
            """)

        let invalidPendingTrainingCondition = """
            NEW.writer_version IS NOT NULL
            AND (
                typeof(NEW.writer_version) != 'integer'
                OR NEW.writer_version != 1
                OR NEW.training_set_schema_version IS NOT 3
                OR NEW.session_key IS NULL
                OR typeof(NEW.session_key) != 'text'
                OR length(trim(NEW.session_key)) = 0
                OR (NEW.epoch_id IS NULL) != (NEW.epoch_revision IS NULL)
                OR (
                    NEW.epoch_revision IS NOT NULL
                    AND (typeof(NEW.epoch_revision) != 'integer' OR NEW.epoch_revision < 1)
                )
            )
            """
        try db.execute(sql: """
            CREATE TRIGGER IF NOT EXISTS trg_pending_training_versioned_ledger_insert
            BEFORE INSERT ON pending_training
            FOR EACH ROW
            WHEN \(invalidPendingTrainingCondition)
            BEGIN
                SELECT RAISE(ABORT, 'invalid_versioned_pending_training');
            END;

            CREATE TRIGGER IF NOT EXISTS trg_pending_training_versioned_ledger_update
            BEFORE UPDATE ON pending_training
            FOR EACH ROW
            WHEN \(invalidPendingTrainingCondition)
            BEGIN
                SELECT RAISE(ABORT, 'invalid_versioned_pending_training');
            END;
            """)

        // 3. pending_replay：writer_version + replay_session_key + 严格触发器
        try db.execute(sql: """
            ALTER TABLE pending_replay
            ADD COLUMN writer_version INTEGER CHECK (
                writer_version IS NULL OR (
                    typeof(writer_version) = 'integer' AND writer_version = 1
                )
            );
            ALTER TABLE pending_replay
            ADD COLUMN replay_session_key TEXT CHECK (
                replay_session_key IS NULL OR (
                    typeof(replay_session_key) = 'text' AND length(trim(replay_session_key)) > 0
                )
            );
            """)

        let invalidPendingReplayCondition = """
            NEW.writer_version IS NOT NULL
            AND (
                typeof(NEW.writer_version) != 'integer'
                OR NEW.writer_version != 1
                OR NEW.training_set_schema_version IS NOT 3
                OR NEW.replay_session_key IS NULL
                OR typeof(NEW.replay_session_key) != 'text'
                OR length(trim(NEW.replay_session_key)) = 0
            )
            """
        try db.execute(sql: """
            CREATE TRIGGER IF NOT EXISTS trg_pending_replay_versioned_ledger_insert
            BEFORE INSERT ON pending_replay
            FOR EACH ROW
            WHEN \(invalidPendingReplayCondition)
            BEGIN
                SELECT RAISE(ABORT, 'invalid_versioned_pending_replay');
            END;

            CREATE TRIGGER IF NOT EXISTS trg_pending_replay_versioned_ledger_update
            BEFORE UPDATE ON pending_replay
            FOR EACH ROW
            WHEN \(invalidPendingReplayCondition)
            BEGIN
                SELECT RAISE(ABORT, 'invalid_versioned_pending_replay');
            END;
            """)

        try db.execute(sql: "PRAGMA user_version = 12")
    }
}
