import Foundation
import GRDB
import Testing
@testable import KlineTrainerContracts
@testable import KlineTrainerPersistence

@Suite("WP-A5 MultiGrid SettingsDAOImpl Persistence")
struct MultiGridSettingsPersistenceTests {

    @Test("Legacy empty settings key decodes default multiGridLayoutConfig; non-default roundtrips and repairAllToDefaults clears it")
    func settingsDAORoundtripAndRepair() throws {
        let dbURL = try AppDBFixture.makeFreshDB()
        defer { try? FileManager.default.removeItem(at: dbURL.deletingLastPathComponent()) }
        let queue = try DatabaseQueue(path: dbURL.path)

        try queue.read { db in
            let initial = try SettingsDAOImpl.loadSettings(db)
            #expect(initial.multiGridLayoutConfig == .default)
        }

        var updated = AppSettings.default
        updated.multiGridLayoutConfig = MultiGridLayoutConfig(
            portraitTemplate: .grid3x2,
            landscapeTemplate: .grid3x3
        )
        try queue.write { db in
            try SettingsDAOImpl.saveSettings(db, settings: updated)
        }

        try queue.read { db in
            let loaded = try SettingsDAOImpl.loadSettings(db)
            #expect(loaded.multiGridLayoutConfig.portraitTemplate == .grid3x2)
            #expect(loaded.multiGridLayoutConfig.landscapeTemplate == .grid3x3)
        }

        // Invalid JSON stored in SQLite (e.g. legacy "2x4") decodes tolerantly without dbCorrupted crash
        try queue.write { db in
            try db.execute(
                sql: "INSERT OR REPLACE INTO settings(key, value) VALUES (?, ?)",
                arguments: ["multi_grid_layout_config", #"{"portraitTemplate":"2x4","landscapeTemplate":"2x2"}"#]
            )
        }
        try queue.read { db in
            let tolerant = try SettingsDAOImpl.loadSettings(db)
            #expect(tolerant.multiGridLayoutConfig.portraitTemplate == nil)
            #expect(tolerant.multiGridLayoutConfig.landscapeTemplate == .grid2x2)
        }

        // repairAllToDefaults resets key cleanly
        try queue.write { db in
            try SettingsDAOImpl.repairAllToDefaults(db)
        }
        try queue.read { db in
            let repaired = try SettingsDAOImpl.loadSettings(db)
            #expect(repaired.multiGridLayoutConfig == .default)
        }
    }
}
