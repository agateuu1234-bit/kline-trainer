import XCTest
@preconcurrency import GRDB
import KlineTrainerContracts
@testable import KlineTrainerPersistence

final class CopySanitizationPersistenceTests: XCTestCase {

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

    func test_legacyMissingCopySanitizationModeKeyDecodesToColorsOnlyWithoutWritingKey() throws {
        let loaded = try db.loadSettings()
        XCTAssertEqual(loaded.copySanitizationMode, CopySanitizationMode.default)
        XCTAssertEqual(loaded.copySanitizationMode, .colorsOnly)

        try db.saveSettings(loaded)
        XCTAssertEqual(try copySanitizationRowCount(), 0)
    }

    func test_roundTripCopySanitizationModesInSQLiteAndPreserveOtherSettings() throws {
        try db.saveSettings(AppSettings(
            commissionRate: 0.00015,
            minCommissionEnabled: false,
            totalCapital: 800_000,
            displayMode: .dark,
            candleGlyphStyle: .extremeEnvelope,
            subChartBarStyle: .continuousMountain,
            chartSkin: .grafana,
            copySanitizationMode: .neutralTerms
        ))
        let loaded = try db.loadSettings()
        XCTAssertEqual(loaded.copySanitizationMode, .neutralTerms)
        XCTAssertEqual(loaded.chartSkin, .grafana)
        XCTAssertEqual(loaded.candleGlyphStyle, .extremeEnvelope)
        XCTAssertEqual(loaded.subChartBarStyle, .continuousMountain)
        XCTAssertEqual(loaded.displayMode, .dark)
        XCTAssertEqual(try copySanitizationRowCount(), 1)

        try db.saveSettings(AppSettings.default)
        XCTAssertEqual(try copySanitizationRowCount(), 0)
        XCTAssertEqual(try db.loadSettings().copySanitizationMode, .colorsOnly)
    }

    func test_unknownCopySanitizationModeRawValueFallsBackLosslesslyToColorsOnly() throws {
        try insertRawSettings([
            ("copy_sanitization_mode", "\"future_corrupt_mode_v99\""),
            ("chart_skin", "biReport"),
            ("candle_glyph_style", "ecgPathLine"),
            ("commission_rate", "0.00025")
        ])
        let loaded = try db.loadSettings()
        XCTAssertEqual(loaded.copySanitizationMode, .colorsOnly)
        XCTAssertEqual(loaded.chartSkin, .biReport)
        XCTAssertEqual(loaded.candleGlyphStyle, .ecgPathLine)
        XCTAssertEqual(loaded.commissionRate, 0.00025, accuracy: 1e-9)
    }

    func test_repairAllToDefaultsClearsCopySanitizationModeKey() throws {
        try db.saveSettings(AppSettings(
            commissionRate: 0.0001,
            minCommissionEnabled: false,
            totalCapital: 1_000_000,
            displayMode: .dark,
            candleGlyphStyle: .horizontalDash,
            subChartBarStyle: .lollipopPins,
            chartSkin: .inkPaper,
            copySanitizationMode: .neutralTerms
        ))
        XCTAssertEqual(try copySanitizationRowCount(), 1)
        try db.repairAllToDefaults()
        XCTAssertEqual(try copySanitizationRowCount(), 0)
        let reloaded = try db.loadSettings()
        XCTAssertEqual(reloaded.copySanitizationMode, .colorsOnly)
        XCTAssertEqual(reloaded.chartSkin, .normal)
    }

    func test_resetCapitalInMemoryAndSQLitePreservesCopySanitizationMode() throws {
        let dao = InMemorySettingsDAO()
        try dao.saveSettings(AppSettings(
            commissionRate: 0.0002,
            minCommissionEnabled: true,
            totalCapital: 500_000,
            displayMode: .light,
            candleGlyphStyle: .directionalChevron,
            subChartBarStyle: .symmetricZeroWave,
            chartSkin: .inkPaper,
            copySanitizationMode: .neutralTerms
        ))
        _ = try dao.resetCapital()
        let inMemReloaded = try dao.loadSettings()
        XCTAssertEqual(inMemReloaded.copySanitizationMode, .neutralTerms)
        XCTAssertEqual(inMemReloaded.chartSkin, .inkPaper)
        XCTAssertEqual(inMemReloaded.totalCapital, AppSettings.defaultTotalCapital)

        try db.saveSettings(AppSettings(
            commissionRate: 0.0002,
            minCommissionEnabled: true,
            totalCapital: 500_000,
            displayMode: .dark,
            candleGlyphStyle: .allHollow,
            subChartBarStyle: .compactHeatmapStrip,
            chartSkin: .biReport,
            copySanitizationMode: .neutralTerms
        ))
        _ = try db.resetCapital()
        let dbReloaded = try db.loadSettings()
        XCTAssertEqual(dbReloaded.copySanitizationMode, .neutralTerms)
        XCTAssertEqual(dbReloaded.chartSkin, .biReport)
        XCTAssertEqual(dbReloaded.totalCapital, AppSettings.defaultTotalCapital)
    }

    @MainActor
    func test_optimisticCopySanitizationStateAndControllerCoalescing() async throws {
        var state = OptimisticCopySanitizationModeState(initialMode: .colorsOnly)
        let t1 = try XCTUnwrap(state.select(.neutralTerms))
        let t2 = try XCTUnwrap(state.select(.colorsOnly))
        XCTAssertEqual(state.selectedMode, .colorsOnly)
        XCTAssertFalse(state.failAndRollbackIfLatest(token: t1, storeMode: .colorsOnly))
        let t3 = try XCTUnwrap(state.select(.neutralTerms))
        XCTAssertEqual(state.selectedMode, .neutralTerms)
        XCTAssertFalse(state.failAndRollbackIfLatest(token: t2, storeMode: .colorsOnly))
        XCTAssertEqual(state.selectedMode, .neutralTerms)
        XCTAssertTrue(state.failAndRollbackIfLatest(token: t3, storeMode: .colorsOnly))
        XCTAssertEqual(state.selectedMode, .colorsOnly)

        let store = SettingsStore(settingsDAO: db)
        let controller = ChartStyleSelectionController(settings: store)
        controller.selectChartSkin(.biReport)
        controller.selectCopySanitizationMode(.neutralTerms)
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(store.settings.chartSkin, .biReport)
        XCTAssertEqual(store.settings.copySanitizationMode, .neutralTerms)
        XCTAssertEqual(try db.loadSettings().copySanitizationMode, .neutralTerms)

        // 验证 SettingsChartStyleContent.summarySubtitle 联动
        XCTAssertEqual(
            SettingsChartStyleContent.summarySubtitle(
                candleStyle: .allSolid,
                subChartStyle: .classicBars,
                chartSkin: .normal,
                copySanitizationMode: .neutralTerms
            ),
            "\(CandleGlyphStyle.allSolid.displayName) · \(SubChartBarStyle.classicBars.displayName)"
        )
        XCTAssertTrue(
            SettingsChartStyleContent.summarySubtitle(
                candleStyle: .allSolid,
                subChartStyle: .classicBars,
                chartSkin: .biReport,
                copySanitizationMode: .neutralTerms
            ).contains("统计术语")
        )
    }

    private func copySanitizationRowCount() throws -> Int {
        let queue = try AppDBFixture.openRaw(at: dbURL)
        return try queue.read { rawDB in
            try Int.fetchOne(rawDB, sql: "SELECT COUNT(*) FROM settings WHERE key = 'copy_sanitization_mode'") ?? -1
        }
    }

    private func insertRawSettings(_ rows: [(String, String)]) throws {
        let queue = try AppDBFixture.openRaw(at: dbURL)
        try queue.write { rawDB in
            for (key, value) in rows {
                try rawDB.execute(
                    sql: "INSERT OR REPLACE INTO settings(key, value) VALUES (?, ?)",
                    arguments: [key, value]
                )
            }
        }
    }
}
