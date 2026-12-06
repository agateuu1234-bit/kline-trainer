import Foundation
@preconcurrency import GRDB

extension AppDBMigrations {

    static func migrate0012TrainingSetClock(_ db: Database) throws {
        try db.execute(sql: """
            ALTER TABLE training_records
            ADD COLUMN training_set_schema_version INTEGER NOT NULL DEFAULT 2
            """)
        try db.execute(sql: """
            ALTER TABLE pending_training
            ADD COLUMN training_set_schema_version INTEGER NOT NULL DEFAULT 2
            """)
        try db.execute(sql: """
            ALTER TABLE pending_replay
            ADD COLUMN training_set_schema_version INTEGER NOT NULL DEFAULT 2
            """)
        try db.execute(sql: "PRAGMA user_version = 10")
    }
}
