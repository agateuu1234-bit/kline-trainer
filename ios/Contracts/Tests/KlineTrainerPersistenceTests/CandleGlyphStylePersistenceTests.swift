import XCTest
@preconcurrency import GRDB
import KlineTrainerContracts
@testable import KlineTrainerPersistence

final class CandleGlyphStylePersistenceTests: XCTestCase {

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

    func test_legacyMissingKeyDecodesToDefaultAllSolidWithoutWritingKey() throws {
        let loaded = try db.loadSettings()
        XCTAssertEqual(loaded.candleGlyphStyle, CandleGlyphStyle.default)
        XCTAssertEqual(loaded.candleGlyphStyle, .allSolid)

        try db.saveSettings(loaded)
        XCTAssertEqual(try glyphStyleRowCount(), 0)
    }

    func test_roundTripAllNonDefaultStylesAndResetToDefaultDeletesKey() throws {
        for style in CandleGlyphStyle.allCases where style != .default {
            try db.saveSettings(AppSettings(
                commissionRate: 0.0001,
                minCommissionEnabled: false,
                totalCapital: 1_000_000,
                displayMode: .system,
                candleGlyphStyle: style
            ))
            let loaded = try db.loadSettings()
            XCTAssertEqual(loaded.candleGlyphStyle, style)
        }

        try db.saveSettings(AppSettings.default)
        XCTAssertEqual(try glyphStyleRowCount(), 0)
        XCTAssertEqual(try db.loadSettings().candleGlyphStyle, .allSolid)
    }

    func test_unknownOrCorruptRawValueFallsBackLosslesslyToDefault() throws {
        try insertRawSettings([
            ("candle_glyph_style", "\"future_unknown_glyph_v99\""),
            ("commission_rate", "0.0003")
        ])
        let loaded = try db.loadSettings()
        XCTAssertEqual(loaded.commissionRate, 0.0003, accuracy: 1e-9)
        XCTAssertEqual(loaded.candleGlyphStyle, .allSolid)
    }

    func test_repairAllToDefaultsClearsCandleGlyphStyleKey() throws {
        let customSettings = makeNonDefaultSettings(.roundedCapsule, mode: .dark)
        try db.saveSettings(customSettings)
        try db.repairAllToDefaults()
        let remainingRows = try glyphStyleRowCount()
        let reloaded = try db.loadSettings()
        XCTAssertEqual(remainingRows, 0)
        XCTAssertEqual(reloaded.candleGlyphStyle, .allSolid)
    }

    private func makeNonDefaultSettings(
        _ style: CandleGlyphStyle,
        mode: DisplayMode = .system
    ) -> AppSettings {
        AppSettings(
            commissionRate: 0.0001,
            minCommissionEnabled: false,
            totalCapital: 1_000_000,
            displayMode: mode,
            candleGlyphStyle: style
        )
    }

    private func glyphStyleRowCount() throws -> Int {
        let queue = try AppDBFixture.openRaw(at: dbURL)
        return try queue.read { rawDB in
            try Int.fetchOne(rawDB, sql: "SELECT COUNT(*) FROM settings WHERE key = 'candle_glyph_style'") ?? -1
        }
    }

    private func insertRawSettings(_ rows: [(String, String)]) throws {
        let queue = try AppDBFixture.openRaw(at: dbURL)
        try queue.write { rawDB in
            try writeRawRows(rows, into: rawDB)
        }
    }

    private func writeRawRows(_ rows: [(String, String)], into rawDB: Database) throws {
        for (key, value) in rows {
            try rawDB.execute(
                sql: "INSERT OR REPLACE INTO settings(key, value) VALUES (?, ?)",
                arguments: [key, value]
            )
        }
    }
}
