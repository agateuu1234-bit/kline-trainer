import Foundation
import GRDB
import Testing
@testable import KlineTrainerContracts
@testable import KlineTrainerPersistence

@MainActor
@Suite("WP-A9 SettingsDAO PositionPresets Persistence")
struct SettingsDAOPositionPresetsTests {

    private nonisolated static let settingsKey = "position_presets_config"

    private func withFreshDB(_ body: (DefaultAppDB, URL) async throws -> Void) async throws {
        let dbURL = try AppDBFixture.makeFreshDB()
        defer { try? FileManager.default.removeItem(at: dbURL.deletingLastPathComponent()) }
        let db = try DefaultAppDB(dbPath: dbURL)
        try await body(db, dbURL)
    }

    private func presetRowCount(at dbURL: URL) throws -> Int {
        let queue = try AppDBFixture.openRaw(at: dbURL)
        return try queue.read { rawDB in
            try Int.fetchOne(
                rawDB,
                sql: "SELECT COUNT(*) FROM settings WHERE key = ?",
                arguments: [Self.settingsKey]
            ) ?? -1
        }
    }

    @Test("缺键回退 .default 且保存默认配置不写入冗余键值")
    func missingKeyFallsBackAndDefaultLeavesNoRow() async throws {
        try await withFreshDB { db, dbURL in
            let initial = try db.loadSettings()
            #expect(initial.positionPresetsConfig == .default)

            try db.saveSettings(AppSettings.default)
            #expect(try presetRowCount(at: dbURL) == 0)
            #expect(try db.loadSettings().positionPresetsConfig == .default)
        }

        let inMemory = InMemorySettingsDAO()
        #expect(try inMemory.loadSettings().positionPresetsConfig == .default)
    }

    @Test("自定义配置经 SQLite 与 InMemorySettingsDAO 往返一致，恢复默认自动删键")
    func customRoundTripAndDefaultPrunesRow() async throws {
        let custom = TradePositionPresetsConfig(presets: [
            .ratio(0.25), .amount(50_000), .shares(500)
        ])

        try await withFreshDB { db, dbURL in
            try db.saveSettings(AppSettings(
                commissionRate: 0.0002,
                minCommissionEnabled: true,
                totalCapital: 500_000,
                displayMode: .dark,
                initialCapital: 300_000,
                positionPresetsConfig: custom
            ))
            #expect(try presetRowCount(at: dbURL) == 1)

            let loaded = try db.loadSettings()
            #expect(loaded.positionPresetsConfig == custom)
            #expect(abs(loaded.commissionRate - 0.0002) < 1e-9)
            #expect(loaded.initialCapital == 300_000)
            #expect(loaded.displayMode == .dark)

            try db.saveSettings(AppSettings.default)
            #expect(try presetRowCount(at: dbURL) == 0)
            #expect(try db.loadSettings().positionPresetsConfig == .default)
        }

        let inMemory = InMemorySettingsDAO()
        var memSettings = AppSettings.default
        memSettings.positionPresetsConfig = custom
        try inMemory.saveSettings(memSettings)
        #expect(try inMemory.loadSettings().positionPresetsConfig == custom)
        _ = try inMemory.resetCapital()
        #expect(try inMemory.loadSettings().positionPresetsConfig == custom)

        memSettings.positionPresetsConfig = .default
        try inMemory.saveSettings(memSettings)
        #expect(try inMemory.loadSettings().positionPresetsConfig == .default)
    }

    @Test("损坏或部分非法 JSON 容错解码不抛 dbCorrupted，且不阻塞 SettingsStore")
    func corruptAndMixedJSONDecodesTolerantlyWithoutBlockingStore() async throws {
        try await withFreshDB { db, dbURL in
            let queue = try AppDBFixture.openRaw(at: dbURL)
            try await queue.write { rawDB in
                try rawDB.execute(
                    sql: "INSERT OR REPLACE INTO settings(key, value) VALUES (?, ?)",
                    arguments: [Self.settingsKey, "{corrupted_json"]
                )
                try rawDB.execute(
                    sql: "INSERT OR REPLACE INTO settings(key, value) VALUES (?, ?)",
                    arguments: ["commission_rate", "0.0003"]
                )
            }

            let loadedCorrupt = try db.loadSettings()
            #expect(loadedCorrupt.positionPresetsConfig == .default)
            #expect(abs(loadedCorrupt.commissionRate - 0.0003) < 1e-9)

            let store = SettingsStore(settingsDAO: db)
            #expect(store.loadError == nil)
            #expect(store.settings.positionPresetsConfig == .default)

            let mixedJSON = """
            [
              {"kind":"unknown","value":100},
              {"kind":"shares","value":150},
              {"kind":"ratio","value":0.334},
              {"kind":"amount","value":12345.6},
              {"kind":"ratio","value":0.33}
            ]
            """
            try await queue.write { rawDB in
                try rawDB.execute(
                    sql: "INSERT OR REPLACE INTO settings(key, value) VALUES (?, ?)",
                    arguments: [Self.settingsKey, mixedJSON]
                )
            }
            let loadedMixed = try db.loadSettings()
            #expect(loadedMixed.positionPresetsConfig.presets == [
                .ratio(0.33), .amount(12_346)
            ])

            let updated = TradePositionPresetsConfig(presets: [.amount(20_000), .shares(400)])
            try await store.update { $0.positionPresetsConfig = updated }
            #expect(try db.loadSettings().positionPresetsConfig == updated)
        }
    }

    @Test("resetCapital 与 resetAllTrainingProgress 保留配置，repairAllToDefaults 清除该键")
    func resetPreservesAndRepairAllToDefaultsClearsKey() async throws {
        let custom = TradePositionPresetsConfig(presets: [.shares(1_000), .ratio(0.5)])
        try await withFreshDB { db, dbURL in
            try db.saveSettings(AppSettings(
                commissionRate: 0.0002,
                minCommissionEnabled: false,
                totalCapital: 120_000,
                displayMode: .system,
                initialCapital: 300_000,
                positionPresetsConfig: custom
            ))

            try db.resetCapital()
            #expect(try db.loadSettings().positionPresetsConfig == custom)

            try db.resetAllTrainingProgress(toCapital: 500_000)
            #expect(try db.loadSettings().positionPresetsConfig == custom)

            try db.repairAllToDefaults()
            #expect(try presetRowCount(at: dbURL) == 0)
            #expect(try db.loadSettings().positionPresetsConfig == .default)
        }
    }

    @Test("SettingsStore.update 抛错时内存 settings 原封保留")
    func settingsStoreUpdateFailurePreservesInMemorySettings() async throws {
        let initial = TradePositionPresetsConfig(presets: [.ratio(0.3), .shares(300)])
        let candidate = TradePositionPresetsConfig(presets: [.amount(80_000), .shares(500)])

        try await withFreshDB { db, dbURL in
            let store = SettingsStore(settingsDAO: db)
            try await store.update {
                $0.commissionRate = 0.0002
                $0.positionPresetsConfig = initial
            }

            let queue = try AppDBFixture.openRaw(at: dbURL)
            try await queue.write { rawDB in
                try rawDB.execute(sql: """
                    CREATE TRIGGER fail_settings_write BEFORE INSERT ON settings
                    BEGIN
                        SELECT RAISE(ABORT, 'simulated write failure');
                    END;
                    """)
            }

            do {
                try await store.update { $0.positionPresetsConfig = candidate }
                Issue.record("期望写入失败时 SettingsStore.update 抛出错误")
            } catch {
                // 预期写入失败
            }

            #expect(store.settings.positionPresetsConfig == initial)
            #expect(abs(store.settings.commissionRate - 0.0002) < 1e-9)
            #expect(try db.loadSettings().positionPresetsConfig == initial)

            try await queue.write { rawDB in
                try rawDB.execute(sql: "DROP TRIGGER fail_settings_write;")
            }
            try await store.update { $0.positionPresetsConfig = candidate }
            #expect(store.settings.positionPresetsConfig == candidate)
            #expect(try db.loadSettings().positionPresetsConfig == candidate)
        }
    }
}
