import XCTest
@preconcurrency import GRDB
import KlineTrainerContracts
@testable import KlineTrainerPersistence

final class ChartSkinPersistenceTests: XCTestCase {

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

    func test_legacyMissingChartSkinKeyDecodesToNormalWithoutWritingKey() throws {
        let loaded = try db.loadSettings()
        XCTAssertEqual(loaded.chartSkin, AppChartSkin.default)
        XCTAssertEqual(loaded.chartSkin, .normal)

        try db.saveSettings(loaded)
        XCTAssertEqual(try chartSkinRowCount(), 0)
    }

    func test_roundTripAll4ChartSkinsInSQLiteAndPreserveOtherSettings() throws {
        for skin in AppChartSkin.allCases where skin != .normal {
            try db.saveSettings(AppSettings(
                commissionRate: 0.00015,
                minCommissionEnabled: false,
                totalCapital: 800_000,
                displayMode: .dark,
                candleGlyphStyle: .extremeEnvelope,
                subChartBarStyle: .continuousMountain,
                chartSkin: skin
            ))
            let loaded = try db.loadSettings()
            XCTAssertEqual(loaded.chartSkin, skin)
            XCTAssertEqual(loaded.candleGlyphStyle, .extremeEnvelope)
            XCTAssertEqual(loaded.subChartBarStyle, .continuousMountain)
            XCTAssertEqual(loaded.displayMode, .dark)
        }

        try db.saveSettings(AppSettings.default)
        XCTAssertEqual(try chartSkinRowCount(), 0)
        XCTAssertEqual(try db.loadSettings().chartSkin, .normal)
    }

    func test_unknownChartSkinRawValueFallsBackLosslesslyToNormal() throws {
        try insertRawSettings([
            ("chart_skin", "\"future_corrupt_skin_v99\""),
            ("candle_glyph_style", "ecgPathLine"),
            ("sub_chart_bar_style", "gaplessStepArea"),
            ("commission_rate", "0.00025")
        ])
        let loaded = try db.loadSettings()
        XCTAssertEqual(loaded.chartSkin, .normal)
        XCTAssertEqual(loaded.candleGlyphStyle, .ecgPathLine)
        XCTAssertEqual(loaded.subChartBarStyle, .gaplessStepArea)
        XCTAssertEqual(loaded.commissionRate, 0.00025, accuracy: 1e-9)
    }

    func test_repairAllToDefaultsClearsChartSkinKey() throws {
        try db.saveSettings(AppSettings(
            commissionRate: 0.0001,
            minCommissionEnabled: false,
            totalCapital: 1_000_000,
            displayMode: .dark,
            candleGlyphStyle: .horizontalDash,
            subChartBarStyle: .lollipopPins,
            chartSkin: .grafana
        ))
        XCTAssertEqual(try chartSkinRowCount(), 1)
        try db.repairAllToDefaults()
        XCTAssertEqual(try chartSkinRowCount(), 0)
        let reloaded = try db.loadSettings()
        XCTAssertEqual(reloaded.chartSkin, .normal)
        XCTAssertEqual(reloaded.candleGlyphStyle, .allSolid)
        XCTAssertEqual(reloaded.subChartBarStyle, .classicBars)
    }

    func test_resetCapitalInMemoryAndSQLitePreservesChartSkin() throws {
        let dao = InMemorySettingsDAO()
        try dao.saveSettings(AppSettings(
            commissionRate: 0.0002,
            minCommissionEnabled: true,
            totalCapital: 500_000,
            displayMode: .light,
            candleGlyphStyle: .directionalChevron,
            subChartBarStyle: .symmetricZeroWave,
            chartSkin: .inkPaper
        ))
        _ = try dao.resetCapital()
        let inMemReloaded = try dao.loadSettings()
        XCTAssertEqual(inMemReloaded.chartSkin, .inkPaper)
        XCTAssertEqual(inMemReloaded.totalCapital, AppSettings.defaultTotalCapital)

        try db.saveSettings(AppSettings(
            commissionRate: 0.0002,
            minCommissionEnabled: true,
            totalCapital: 500_000,
            displayMode: .dark,
            candleGlyphStyle: .allHollow,
            subChartBarStyle: .compactHeatmapStrip,
            chartSkin: .biReport
        ))
        _ = try db.resetCapital()
        let dbReloaded = try db.loadSettings()
        XCTAssertEqual(dbReloaded.chartSkin, .biReport)
        XCTAssertEqual(dbReloaded.totalCapital, AppSettings.defaultTotalCapital)
    }

    @MainActor
    func test_optimisticChartSkinStateAndControllerCoalescing() async throws {
        var state = OptimisticChartSkinState(initialSkin: .normal)
        let t1 = try XCTUnwrap(state.select(.biReport))
        let t2 = try XCTUnwrap(state.select(.inkPaper))
        XCTAssertEqual(state.selectedSkin, .inkPaper)
        XCTAssertFalse(state.failAndRollbackIfLatest(token: t1, storeSkin: .normal))
        XCTAssertEqual(state.selectedSkin, .inkPaper)
        XCTAssertTrue(state.failAndRollbackIfLatest(token: t2, storeSkin: .normal))
        XCTAssertEqual(state.selectedSkin, .normal)

        let store = SettingsStore(settingsDAO: db)
        let controller = ChartStyleSelectionController(settings: store)
        controller.select(.openCloseRibbon)
        controller.selectSubChartStyle(.gaplessStepArea)
        controller.selectChartSkin(.grafana)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(store.settings.candleGlyphStyle, .openCloseRibbon)
        XCTAssertEqual(store.settings.subChartBarStyle, .gaplessStepArea)
        XCTAssertEqual(store.settings.chartSkin, .grafana)
        XCTAssertEqual(try db.loadSettings().chartSkin, .grafana)
    }

    private func chartSkinRowCount() throws -> Int {
        let queue = try AppDBFixture.openRaw(at: dbURL)
        return try queue.read { rawDB in
            try Int.fetchOne(rawDB, sql: "SELECT COUNT(*) FROM settings WHERE key = 'chart_skin'") ?? -1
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
