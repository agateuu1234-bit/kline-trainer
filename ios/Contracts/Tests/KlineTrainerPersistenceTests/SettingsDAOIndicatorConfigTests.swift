import XCTest
import KlineTrainerContracts
@testable import KlineTrainerPersistence

final class SettingsDAOIndicatorConfigTests: XCTestCase {

    private var dbURL: URL!
    private var db: DefaultAppDB!

    override func setUp() async throws {
        dbURL = try AppDBFixture.makeFreshDB()
        db = try DefaultAppDB(dbPath: dbURL)
    }

    override func tearDown() async throws {
        db = nil
        try? FileManager.default.removeItem(at: dbURL.deletingLastPathComponent())
    }

    func test_defaultConfigLeavesNoExtraRowInSettingsTable() throws {
        let s = AppSettings(
            commissionRate: 0.0002,
            minCommissionEnabled: true,
            totalCapital: 1_000_000,
            displayMode: .dark,
            initialCapital: 500_000,
            chartIndicatorConfig: .default
        )
        try db.saveSettings(s)
        let queue = try AppDBFixture.openRaw(at: dbURL)
        let rowCount: Int = try queue.read { rawDB in
            try Int.fetchOne(rawDB, sql: "SELECT COUNT(*) FROM settings WHERE key = 'chart_indicator_config'") ?? -1
        }
        XCTAssertEqual(rowCount, 0)
        XCTAssertEqual(try db.loadSettings().chartIndicatorConfig, .default)
    }

    func test_customConfigRoundTripAndResetBackToDefaultDeletesKey() throws {
        var custom = ChartIndicatorConfig.default
        custom.main.maLines[0].isEnabled = true
        custom.main.maLines[0].period = 13
        custom.main.boll = BOLLConfig(isEnabled: false, period: 26, multiplier: 2.5)
        custom.subChart1 = .kdj
        custom.subChart2 = .none
        custom.subChartParams.kdj = KDJParams(period: 14, kSmooth: 5, dSmooth: 5)

        try db.saveSettings(AppSettings(
            commissionRate: 0.0001,
            minCommissionEnabled: false,
            totalCapital: 1_000_000,
            displayMode: .system,
            chartIndicatorConfig: custom
        ))

        let loaded = try db.loadSettings()
        XCTAssertEqual(loaded.chartIndicatorConfig, custom.normalized())

        try db.saveSettings(AppSettings.default)
        let queue = try AppDBFixture.openRaw(at: dbURL)
        let rowCount: Int = try queue.read { rawDB in
            try Int.fetchOne(rawDB, sql: "SELECT COUNT(*) FROM settings WHERE key = 'chart_indicator_config'") ?? -1
        }
        XCTAssertEqual(rowCount, 0)
        XCTAssertEqual(try db.loadSettings().chartIndicatorConfig, .default)
    }

    func test_corruptedJSONFallsBackTolerantlyWithoutThrowingDBCorrupted() throws {
        let queue = try AppDBFixture.openRaw(at: dbURL)
        try queue.write { rawDB in
            try rawDB.execute(
                sql: "INSERT OR REPLACE INTO settings(key, value) VALUES (?, ?)",
                arguments: ["chart_indicator_config", "{corrupted json value"]
            )
            try rawDB.execute(
                sql: "INSERT OR REPLACE INTO settings(key, value) VALUES (?, ?)",
                arguments: ["commission_rate", "0.0003"]
            )
        }
        let loaded = try db.loadSettings()
        XCTAssertEqual(loaded.commissionRate, 0.0003, accuracy: 1e-9)
        XCTAssertEqual(loaded.chartIndicatorConfig, .default)
    }

    func test_repairAllToDefaultsClearsChartIndicatorConfigKey() throws {
        var custom = ChartIndicatorConfig.default
        custom.main.nakedMode = true
        try db.saveSettings(AppSettings(
            commissionRate: 0.0001,
            minCommissionEnabled: false,
            totalCapital: 1_000_000,
            displayMode: .system,
            chartIndicatorConfig: custom
        ))
        try db.repairAllToDefaults()
        XCTAssertEqual(try db.loadSettings().chartIndicatorConfig, .default)
    }

    func test_inMemorySettingsDAOPreservesChartIndicatorConfigOnResetCapital() throws {
        let dao = InMemorySettingsDAO()
        var custom = ChartIndicatorConfig.default
        custom.subChart1 = .rsi
        custom.subChart2 = .atr
        try dao.saveSettings(AppSettings(
            commissionRate: 0.0002,
            minCommissionEnabled: false,
            totalCapital: 200_000,
            displayMode: .dark,
            initialCapital: 500_000,
            chartIndicatorConfig: custom
        ))
        try dao.resetCapital()
        let loaded = try dao.loadSettings()
        XCTAssertEqual(loaded.totalCapital, 500_000)
        XCTAssertEqual(loaded.chartIndicatorConfig, custom.normalized())
    }
}
