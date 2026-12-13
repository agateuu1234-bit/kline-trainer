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
        let queue = try AppDBFixture.openRaw(at: dbURL)
        let rowCount: Int = try queue.read { rawDB in
            try Int.fetchOne(rawDB, sql: "SELECT COUNT(*) FROM settings WHERE key = 'candle_glyph_style'") ?? -1
        }
        XCTAssertEqual(rowCount, 0)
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
        let queue = try AppDBFixture.openRaw(at: dbURL)
        let rowCount: Int = try queue.read { rawDB in
            try Int.fetchOne(rawDB, sql: "SELECT COUNT(*) FROM settings WHERE key = 'candle_glyph_style'") ?? -1
        }
        XCTAssertEqual(rowCount, 0)
        XCTAssertEqual(try db.loadSettings().candleGlyphStyle, .allSolid)
    }

    func test_unknownOrCorruptRawValueFallsBackLosslesslyToDefault() throws {
        let queue = try AppDBFixture.openRaw(at: dbURL)
        try queue.write { rawDB in
            try rawDB.execute(
                sql: "INSERT OR REPLACE INTO settings(key, value) VALUES (?, ?)",
                arguments: ["candle_glyph_style", "\"future_unknown_glyph_v99\""]
            )
            try rawDB.execute(
                sql: "INSERT OR REPLACE INTO settings(key, value) VALUES (?, ?)",
                arguments: ["commission_rate", "0.0003"]
            )
        }
        let loaded = try db.loadSettings()
        XCTAssertEqual(loaded.commissionRate, 0.0003, accuracy: 1e-9)
        XCTAssertEqual(loaded.candleGlyphStyle, .allSolid)
    }

    func test_repairAllToDefaultsClearsCandleGlyphStyleKey() throws {
        try db.saveSettings(AppSettings(
            commissionRate: 0.0001,
            minCommissionEnabled: false,
            totalCapital: 1_000_000,
            displayMode: .dark,
            candleGlyphStyle: .roundedCapsule
        ))
        try db.repairAllToDefaults()
        let queue = try AppDBFixture.openRaw(at: dbURL)
        let rowCount: Int = try queue.read { rawDB in
            try Int.fetchOne(rawDB, sql: "SELECT COUNT(*) FROM settings WHERE key = 'candle_glyph_style'") ?? -1
        }
        XCTAssertEqual(rowCount, 0)
        XCTAssertEqual(try db.loadSettings().candleGlyphStyle, .allSolid)
    }
}
