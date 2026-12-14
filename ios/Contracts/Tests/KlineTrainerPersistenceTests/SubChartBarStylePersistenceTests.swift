import XCTest
@preconcurrency import GRDB
import KlineTrainerContracts
@testable import KlineTrainerPersistence

final class SubChartBarStylePersistenceTests: XCTestCase {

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

    func test_legacyMissingSubChartKeyDecodesToDefaultClassicBarsWithoutWritingKey() throws {
        let loaded = try db.loadSettings()
        XCTAssertEqual(loaded.subChartBarStyle, SubChartBarStyle.default)
        XCTAssertEqual(loaded.subChartBarStyle, .classicBars)

        try db.saveSettings(loaded)
        XCTAssertEqual(try subChartStyleRowCount(), 0)
    }

    func test_roundTripAll19MainAnd7SubChartStyles() throws {
        for subStyle in SubChartBarStyle.allCases where subStyle != .default {
            try db.saveSettings(AppSettings(
                commissionRate: 0.0001,
                minCommissionEnabled: false,
                totalCapital: 1_000_000,
                displayMode: .system,
                candleGlyphStyle: .extremeEnvelope,
                subChartBarStyle: subStyle
            ))
            let loaded = try db.loadSettings()
            XCTAssertEqual(loaded.subChartBarStyle, subStyle)
            XCTAssertEqual(loaded.candleGlyphStyle, .extremeEnvelope)
        }

        for mainStyle in CandleGlyphGroup.telemetryAndDots.styles {
            try db.saveSettings(AppSettings(
                commissionRate: 0.0001,
                minCommissionEnabled: false,
                totalCapital: 1_000_000,
                displayMode: .system,
                candleGlyphStyle: mainStyle,
                subChartBarStyle: .continuousMountain
            ))
            let loaded = try db.loadSettings()
            XCTAssertEqual(loaded.candleGlyphStyle, mainStyle)
            XCTAssertEqual(loaded.subChartBarStyle, .continuousMountain)
        }

        try db.saveSettings(AppSettings.default)
        XCTAssertEqual(try subChartStyleRowCount(), 0)
        XCTAssertEqual(try db.loadSettings().subChartBarStyle, .classicBars)
    }

    func test_unknownSubChartRawValueFallsBackLosslessly() throws {
        try insertRawSettings([
            ("sub_chart_bar_style", "unknown_subchart_v99"),
            ("candle_glyph_style", "ecgPathLine"),
            ("commission_rate", "0.00025")
        ])
        let loaded = try db.loadSettings()
        XCTAssertEqual(loaded.subChartBarStyle, .classicBars)
        XCTAssertEqual(loaded.candleGlyphStyle, .ecgPathLine)
        XCTAssertEqual(loaded.commissionRate, 0.00025, accuracy: 1e-9)
    }

    func test_repairAllToDefaultsClearsSubChartStyleKey() throws {
        try db.saveSettings(AppSettings(
            commissionRate: 0.0001,
            minCommissionEnabled: false,
            totalCapital: 1_000_000,
            displayMode: .dark,
            candleGlyphStyle: .horizontalDash,
            subChartBarStyle: .lollipopPins
        ))
        try db.repairAllToDefaults()
        XCTAssertEqual(try subChartStyleRowCount(), 0)
        let reloaded = try db.loadSettings()
        XCTAssertEqual(reloaded.subChartBarStyle, .classicBars)
        XCTAssertEqual(reloaded.candleGlyphStyle, .allSolid)
    }

    func test_inMemoryResetCapitalPreservesBothChartStyles() throws {
        let dao = InMemorySettingsDAO()
        try dao.saveSettings(AppSettings(
            commissionRate: 0.0002,
            minCommissionEnabled: true,
            totalCapital: 500_000,
            displayMode: .dark,
            candleGlyphStyle: .directionalChevron,
            subChartBarStyle: .symmetricZeroWave
        ))
        _ = try dao.resetCapital()
        let reloaded = try dao.loadSettings()
        XCTAssertEqual(reloaded.candleGlyphStyle, .directionalChevron)
        XCTAssertEqual(reloaded.subChartBarStyle, .symmetricZeroWave)
    }

    @MainActor
    func test_optimisticSubChartStateAndControllerCoalescing() async throws {
        var state = OptimisticSubChartBarStyleState(initialStyle: .classicBars)
        let t1 = try XCTUnwrap(state.select(.tightGaplessBars))
        let t2 = try XCTUnwrap(state.select(.lollipopPins))
        XCTAssertEqual(state.selectedStyle, .lollipopPins)
        XCTAssertFalse(state.failAndRollbackIfLatest(token: t1, storeStyle: .classicBars))
        XCTAssertEqual(state.selectedStyle, .lollipopPins)
        XCTAssertTrue(state.failAndRollbackIfLatest(token: t2, storeStyle: .classicBars))
        XCTAssertEqual(state.selectedStyle, .classicBars)

        let store = SettingsStore(settingsDAO: db)
        let controller = ChartStyleSelectionController(settings: store)
        controller.select(.openCloseRibbon)
        controller.selectSubChartStyle(.gaplessStepArea)
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(store.settings.candleGlyphStyle, .openCloseRibbon)
        XCTAssertEqual(store.settings.subChartBarStyle, .gaplessStepArea)
    }

    private func subChartStyleRowCount() throws -> Int {
        let queue = try AppDBFixture.openRaw(at: dbURL)
        return try queue.read { rawDB in
            try Int.fetchOne(rawDB, sql: "SELECT COUNT(*) FROM settings WHERE key = 'sub_chart_bar_style'") ?? -1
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
