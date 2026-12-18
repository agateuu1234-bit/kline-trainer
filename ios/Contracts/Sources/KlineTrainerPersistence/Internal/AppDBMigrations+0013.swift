import Foundation
@preconcurrency import GRDB

extension AppDBMigrations {

    static func migrate0013ImmutableCacheManifest(_ db: Database) throws {
        try db.execute(sql: """
            CREATE TABLE IF NOT EXISTS cache_objects (
                content_sha256 TEXT PRIMARY KEY CHECK(
                    length(content_sha256) = 64 AND content_sha256 NOT GLOB '*[^0-9a-f]*'
                ),
                storage_rel_path TEXT NOT NULL UNIQUE,
                schema_version INTEGER NOT NULL CHECK(schema_version >= 2),
                byte_size INTEGER NOT NULL CHECK(byte_size > 0),
                stock_code TEXT NOT NULL,
                stock_name TEXT NOT NULL,
                start_datetime INTEGER NOT NULL,
                end_datetime INTEGER NOT NULL,
                last_accessed_at_ns INTEGER NOT NULL,
                created_at INTEGER NOT NULL
            )
            """)

        try db.execute(sql: """
            CREATE TABLE IF NOT EXISTS cache_bindings (
                logical_filename TEXT NOT NULL CHECK(length(logical_filename) > 0),
                schema_version INTEGER NOT NULL CHECK(schema_version >= 2),
                bound_sha256 TEXT CHECK(
                    bound_sha256 IS NULL OR (length(bound_sha256) = 64 AND bound_sha256 NOT GLOB '*[^0-9a-f]*')
                ),
                training_set_id INTEGER,
                binding_state TEXT NOT NULL CHECK(binding_state IN ('bound', 'legacy_unbound', 'conflicted')),
                is_installed INTEGER NOT NULL DEFAULT 0 CHECK(is_installed IN (0, 1)),
                has_local_owner INTEGER NOT NULL DEFAULT 0 CHECK(has_local_owner IN (0, 1)),
                CHECK(binding_state != 'bound' OR bound_sha256 IS NOT NULL),
                PRIMARY KEY (logical_filename, schema_version)
            )
            """)

        try db.execute(sql: """
            CREATE INDEX IF NOT EXISTS idx_cache_bindings_sha_installed
            ON cache_bindings(bound_sha256, is_installed)
            """)

        try db.execute(sql: "ALTER TABLE download_acceptance_journal ADD COLUMN content_sha256 TEXT")
        try db.execute(sql: "ALTER TABLE download_acceptance_journal ADD COLUMN logical_filename TEXT")
        try db.execute(sql: "ALTER TABLE download_acceptance_journal ADD COLUMN schema_version INTEGER")

        try db.execute(sql: """
            INSERT OR IGNORE INTO cache_bindings
              (logical_filename, schema_version, bound_sha256, training_set_id,
               binding_state, is_installed, has_local_owner)
            SELECT training_set_filename, training_set_schema_version, NULL, NULL,
                   'legacy_unbound', 0, 0
            FROM training_records
            WHERE length(training_set_filename) > 0 AND training_set_schema_version >= 2
            """)

        try db.execute(sql: """
            INSERT OR IGNORE INTO cache_bindings
              (logical_filename, schema_version, bound_sha256, training_set_id,
               binding_state, is_installed, has_local_owner)
            SELECT training_set_filename, training_set_schema_version, NULL, NULL,
                   'legacy_unbound', 0, 0
            FROM pending_training
            WHERE length(training_set_filename) > 0 AND training_set_schema_version >= 2
            """)

        try db.execute(sql: """
            INSERT OR IGNORE INTO cache_bindings
              (logical_filename, schema_version, bound_sha256, training_set_id,
               binding_state, is_installed, has_local_owner)
            SELECT training_set_filename, training_set_schema_version, NULL, NULL,
                   'legacy_unbound', 0, 0
            FROM pending_replay
            WHERE length(training_set_filename) > 0 AND training_set_schema_version >= 2
            """)

        try db.execute(sql: "PRAGMA user_version = 11")
    }
}
