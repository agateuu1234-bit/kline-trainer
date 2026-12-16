import Foundation
import GRDB
import Testing
@testable import KlineTrainerContracts
@testable import KlineTrainerPersistence

@Suite("WP-A6 PadSubChartCapacityConfig Persistence")
struct PadSubChartCapacityPersistenceTests {

    @Test("Legacy missing key defaults to .auto; roundtrip, tolerant decode & repairAllToDefaults work")
    func persistenceRoundtripAndTolerantDecode() throws {
        let dbURL = try AppDBFixture.makeFreshDB()
        defer { try? FileManager.default.removeItem(at: dbURL.deletingLastPathComponent()) }
        let queue = try DatabaseQueue(path: dbURL.path)

        try queue.read { db in
            let initial = try SettingsDAOImpl.loadSettings(db)
            #expect(initial.padSubChartCapacityConfig == .default)
        }

        var updated = AppSettings.default
        updated.padSubChartCapacityConfig = PadSubChartCapacityConfig(
            portrait1Row: .four,
            portrait2Rows: .two,
            portrait3Rows: .one,
            landscape1Row: .three,
            landscape2Rows: .zero,
            landscape3Rows: .two
        )
        try queue.write { db in
            try SettingsDAOImpl.saveSettings(db, settings: updated)
        }

        try queue.read { db in
            let loaded = try SettingsDAOImpl.loadSettings(db)
            #expect(loaded.padSubChartCapacityConfig == updated.padSubChartCapacityConfig)
        }

        // Partial/unknown JSON values degrade losslessly to .auto without dbCorrupted error
        try queue.write { db in
            try db.execute(
                sql: "INSERT OR REPLACE INTO settings(key, value) VALUES (?, ?)",
                arguments: [
                    "pad_sub_chart_capacity_config",
                    #"{"portrait1Row":"99","landscape3Rows":"2"}"#
                ]
            )
        }
        try queue.read { db in
            let tolerant = try SettingsDAOImpl.loadSettings(db)
            #expect(tolerant.padSubChartCapacityConfig.portrait1Row == .auto)
            #expect(tolerant.padSubChartCapacityConfig.portrait2Rows == .auto)
            #expect(tolerant.padSubChartCapacityConfig.landscape3Rows == .two)
        }

        // Corrupt non-JSON string also decodes tolerantly to .default
        try queue.write { db in
            try db.execute(
                sql: "INSERT OR REPLACE INTO settings(key, value) VALUES (?, ?)",
                arguments: ["pad_sub_chart_capacity_config", "not-json"]
            )
        }
        try queue.read { db in
            let corrupt = try SettingsDAOImpl.loadSettings(db)
            #expect(corrupt.padSubChartCapacityConfig == .default)
        }

        // Non-default then repairAllToDefaults clears it
        try queue.write { db in
            try SettingsDAOImpl.saveSettings(db, settings: updated)
            try SettingsDAOImpl.repairAllToDefaults(db)
        }
        try queue.read { db in
            let repaired = try SettingsDAOImpl.loadSettings(db)
            #expect(repaired.padSubChartCapacityConfig == .default)
        }
    }
}
