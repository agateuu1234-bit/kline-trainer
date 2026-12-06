import XCTest
import KlineTrainerContracts
@testable import KlineTrainerPersistence

final class DefaultSettingsDAOTests: XCTestCase {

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

    // 用例 1：fresh DB loadSettings 返回默认（资金默认=初始 100 万 #6；其它字段 zero-value）
    func test_loadSettings_on_fresh_db_returns_defaults() throws {
        let s = try db.loadSettings()
        XCTAssertEqual(s.commissionRate, 0)
        XCTAssertEqual(s.minCommissionEnabled, false)
        XCTAssertEqual(s.totalCapital, 1_000_000)   // 默认 100 万，开局可交易
        XCTAssertEqual(s.initialCapital, 1_000_000)
        XCTAssertEqual(s.displayMode, .system)
    }

    // 用例 2：saveSettings → loadSettings roundtrip（R-plan-22-1：total_capital 单写者，saveSettings 不写；initial_capital 为用户偏好，可写）
    func test_saveSettings_then_load_roundtrip() throws {
        let s = AppSettings(commissionRate: 0.0003, minCommissionEnabled: true,
                            totalCapital: 50_000, displayMode: .dark, initialCapital: 500_000)
        try db.saveSettings(s)
        let loaded = try db.loadSettings()
        XCTAssertEqual(loaded.commissionRate, 0.0003, accuracy: 1e-9)
        XCTAssertEqual(loaded.minCommissionEnabled, true)
        XCTAssertEqual(loaded.totalCapital, 1_000_000)   // R-plan-22-1：saveSettings 不写 total_capital → 缺键默认 100 万
        XCTAssertEqual(loaded.initialCapital, 500_000)
        XCTAssertEqual(loaded.displayMode, .dark)
    }

    // 用例 3：saveSettings 二次覆盖（偏好键；total_capital 单写者不经此路径）
    func test_saveSettings_overwrites_existing() throws {
        try db.saveSettings(AppSettings(commissionRate: 0.0001, minCommissionEnabled: false,
                                        totalCapital: 10_000, displayMode: .light, initialCapital: 200_000))
        try db.saveSettings(AppSettings(commissionRate: 0.0003, minCommissionEnabled: true,
                                        totalCapital: 30_000, displayMode: .dark, initialCapital: 800_000))
        let loaded = try db.loadSettings()
        XCTAssertEqual(loaded.commissionRate, 0.0003, accuracy: 1e-9)
        XCTAssertEqual(loaded.totalCapital, 1_000_000)   // R-plan-22-1：未写 total_capital → 缺键默认 100 万
        XCTAssertEqual(loaded.initialCapital, 800_000)
        XCTAssertEqual(loaded.displayMode, .dark)

        // 物理验证：表恰好 4 行（commission_rate / min_commission_enabled / display_mode / initial_capital；total_capital 单写者不写）
        let queue = try AppDBFixture.openRaw(at: dbURL)
        let count: Int = try queue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM settings") ?? -1
        }
        XCTAssertEqual(count, 4)
    }

    // 用例 19（R-plan-13-1）：setTotalCapital 拒负值（权威资金不得为负）
    func test_setTotalCapital_rejects_negative() throws {
        XCTAssertThrowsError(try db.dbQueue.write { try SettingsDAOImpl.setTotalCapital($0, -1) }) { err in
            guard let appErr = err as? AppError, case .internalError = appErr else {
                return XCTFail("期望 .internalError，实际 \(err)")
            }
        }
    }

    // 用例 4：resetCapital 把 total_capital 写回默认 100 万（未自定义 initial_capital 时），其它字段保留
    func test_resetCapital_sets_default_capital_other_fields_intact() throws {
        try db.saveSettings(AppSettings(commissionRate: 0.0003, minCommissionEnabled: true,
                                        totalCapital: 50_000, displayMode: .dark))
        try db.resetCapital()
        let loaded = try db.loadSettings()
        XCTAssertEqual(loaded.totalCapital, 1_000_000)
        XCTAssertEqual(loaded.initialCapital, 1_000_000)
        XCTAssertEqual(loaded.commissionRate, 0.0003, accuracy: 1e-9)
        XCTAssertEqual(loaded.minCommissionEnabled, true)
        XCTAssertEqual(loaded.displayMode, .dark)
    }

    // 用例 5：resetCapital fresh DB 创建 total_capital=默认 100 万 行
    func test_resetCapital_on_fresh_db_creates_default_capital_row() throws {
        try db.resetCapital()
        let queue = try AppDBFixture.openRaw(at: dbURL)
        let val: String? = try queue.read { db in
            try String.fetchOne(db, sql:
                "SELECT value FROM settings WHERE key = 'total_capital'")
        }
        XCTAssertEqual(val, "1000000.0")
    }

    // 用例 6：DisplayMode 三个 case 均可 roundtrip
    func test_displayMode_all_three_cases_roundtrip() throws {
        for mode: DisplayMode in [.light, .dark, .system] {
            try db.saveSettings(AppSettings(commissionRate: 0, minCommissionEnabled: false,
                                            totalCapital: 0, displayMode: mode))
            XCTAssertEqual(try db.loadSettings().displayMode, mode)
        }
    }

    // 用例 7（R1 新增 codex high-2）：commission_rate 列含 garbage → .dbCorrupted（不静默回 0）
    func test_loadSettings_malformed_commission_rate_throws_dbCorrupted() throws {
        let queue = try AppDBFixture.openRaw(at: dbURL)
        try queue.write { db in
            try db.execute(sql:
                "INSERT OR REPLACE INTO settings(key, value) VALUES (?, ?)",
                arguments: ["commission_rate", "garbage_not_a_number"])
        }
        XCTAssertThrowsError(try db.loadSettings()) { err in
            guard let appErr = err as? AppError,
                  case .persistence(.dbCorrupted) = appErr else {
                return XCTFail("期望 .persistence(.dbCorrupted)，实际 \(err)")
            }
        }
    }

    // 用例 8（R1 新增）：display_mode 列含未知 enum case → .dbCorrupted
    func test_loadSettings_unknown_displayMode_throws_dbCorrupted() throws {
        let queue = try AppDBFixture.openRaw(at: dbURL)
        try queue.write { db in
            try db.execute(sql:
                "INSERT OR REPLACE INTO settings(key, value) VALUES (?, ?)",
                arguments: ["display_mode", "purple"])
        }
        XCTAssertThrowsError(try db.loadSettings()) { err in
            guard let appErr = err as? AppError,
                  case .persistence(.dbCorrupted) = appErr else {
                return XCTFail("期望 .persistence(.dbCorrupted)，实际 \(err)")
            }
        }
    }

    // 用例 9（R1 新增）：min_commission_enabled 列含非 bool 串 → .dbCorrupted
    func test_loadSettings_malformed_bool_throws_dbCorrupted() throws {
        let queue = try AppDBFixture.openRaw(at: dbURL)
        try queue.write { db in
            try db.execute(sql:
                "INSERT OR REPLACE INTO settings(key, value) VALUES (?, ?)",
                arguments: ["min_commission_enabled", "yes"])
        }
        XCTAssertThrowsError(try db.loadSettings()) { err in
            guard let appErr = err as? AppError,
                  case .persistence(.dbCorrupted) = appErr else {
                return XCTFail("期望 .persistence(.dbCorrupted)，实际 \(err)")
            }
        }
    }

    // 用例 10（R1 新增）：partial keys（仅 commission_rate）→ 缺失 key 走默认（capital 缺→10 万 #6）
    func test_loadSettings_partial_keys_missing_uses_default() throws {
        let queue = try AppDBFixture.openRaw(at: dbURL)
        try queue.write { db in
            try db.execute(sql:
                "INSERT OR REPLACE INTO settings(key, value) VALUES (?, ?)",
                arguments: ["commission_rate", "0.0005"])
        }
        let s = try db.loadSettings()
        XCTAssertEqual(s.commissionRate, 0.0005, accuracy: 1e-9)
        XCTAssertEqual(s.minCommissionEnabled, false)
        XCTAssertEqual(s.totalCapital, 1_000_000)
        XCTAssertEqual(s.initialCapital, 1_000_000)
        XCTAssertEqual(s.displayMode, .system)
    }

    // 用例 11（R2 新增 codex med-3）：commission_rate 列含 "NaN" → .dbCorrupted
    func test_loadSettings_NaN_value_throws_dbCorrupted() throws {
        let queue = try AppDBFixture.openRaw(at: dbURL)
        try queue.write { db in
            try db.execute(sql:
                "INSERT OR REPLACE INTO settings(key, value) VALUES (?, ?)",
                arguments: ["commission_rate", "NaN"])
        }
        XCTAssertThrowsError(try db.loadSettings()) { err in
            guard let appErr = err as? AppError,
                  case .persistence(.dbCorrupted) = appErr else {
                return XCTFail("期望 .persistence(.dbCorrupted) on NaN，实际 \(err)")
            }
        }
    }

    // 用例 12（R2 新增 codex med-3）：total_capital 列含 "Infinity" → .dbCorrupted
    func test_loadSettings_infinity_value_throws_dbCorrupted() throws {
        let queue = try AppDBFixture.openRaw(at: dbURL)
        try queue.write { db in
            try db.execute(sql:
                "INSERT OR REPLACE INTO settings(key, value) VALUES (?, ?)",
                arguments: ["total_capital", "Infinity"])
        }
        XCTAssertThrowsError(try db.loadSettings()) { err in
            guard let appErr = err as? AppError,
                  case .persistence(.dbCorrupted) = appErr else {
                return XCTFail("期望 .persistence(.dbCorrupted) on Infinity，实际 \(err)")
            }
        }
    }

    // 用例 13（R2 新增 codex med-3）：saveSettings 入参 NaN commissionRate → 拒绝（internalError）
    func test_saveSettings_with_NaN_commission_throws_internalError() throws {
        let bad = AppSettings(commissionRate: .nan, minCommissionEnabled: false,
                              totalCapital: 10_000, displayMode: .system)
        XCTAssertThrowsError(try db.saveSettings(bad)) { err in
            guard let appErr = err as? AppError,
                  case .internalError(let module, _) = appErr else {
                return XCTFail("期望 .internalError，实际 \(err)")
            }
            XCTAssertTrue(module.contains("SettingsDAO"))
        }
    }

    // 用例 14（R2 新增 codex med-3）：saveSettings 入参 inf totalCapital → 拒绝
    func test_saveSettings_with_inf_capital_throws_internalError() throws {
        let bad = AppSettings(commissionRate: 0.0003, minCommissionEnabled: false,
                              totalCapital: .infinity, displayMode: .system)
        XCTAssertThrowsError(try db.saveSettings(bad)) { err in
            guard let appErr = err as? AppError,
                  case .internalError = appErr else {
                return XCTFail("期望 .internalError，实际 \(err)")
            }
        }
    }

    // 用例 15（R-plan-6-1）：saveSettings 入参负 commissionRate → 拒绝（internalError）
    func test_saveSettings_with_negative_commission_throws_internalError() throws {
        let bad = AppSettings(commissionRate: -0.1, minCommissionEnabled: false,
                              totalCapital: 10_000, displayMode: .system)
        XCTAssertThrowsError(try db.saveSettings(bad)) { err in
            guard let appErr = err as? AppError,
                  case .internalError(let module, _) = appErr else {
                return XCTFail("期望 .internalError，实际 \(err)")
            }
            XCTAssertTrue(module.contains("SettingsDAO"))
        }
    }

    // 用例 16（R-plan-6-1）：saveSettings 入参负 totalCapital → 拒绝（internalError）
    func test_saveSettings_with_negative_capital_throws_internalError() throws {
        let bad = AppSettings(commissionRate: 0.0001, minCommissionEnabled: false,
                              totalCapital: -1, displayMode: .system)
        XCTAssertThrowsError(try db.saveSettings(bad)) { err in
            guard let appErr = err as? AppError,
                  case .internalError = appErr else {
                return XCTFail("期望 .internalError，实际 \(err)")
            }
        }
    }

    // 用例 17（R-plan-6-1）：DB 含 commission_rate=-0.1 → loadSettings 抛 .dbCorrupted
    func test_loadSettings_negative_commission_rate_throws_dbCorrupted() throws {
        let queue = try AppDBFixture.openRaw(at: dbURL)
        try queue.write { db in
            try db.execute(sql:
                "INSERT OR REPLACE INTO settings(key, value) VALUES (?, ?)",
                arguments: ["commission_rate", "-0.1"])
        }
        XCTAssertThrowsError(try db.loadSettings()) { err in
            guard let appErr = err as? AppError,
                  case .persistence(.dbCorrupted) = appErr else {
                return XCTFail("期望 .persistence(.dbCorrupted) on negative commission，实际 \(err)")
            }
        }
    }

    // 用例 18（R-plan-6-1）：DB 含 total_capital=-1 → loadSettings 抛 .dbCorrupted
    func test_loadSettings_negative_total_capital_throws_dbCorrupted() throws {
        let queue = try AppDBFixture.openRaw(at: dbURL)
        try queue.write { db in
            try db.execute(sql:
                "INSERT OR REPLACE INTO settings(key, value) VALUES (?, ?)",
                arguments: ["total_capital", "-1"])
        }
        XCTAssertThrowsError(try db.loadSettings()) { err in
            guard let appErr = err as? AppError,
                  case .persistence(.dbCorrupted) = appErr else {
                return XCTFail("期望 .persistence(.dbCorrupted) on negative capital，实际 \(err)")
            }
        }
    }

    // 用例 20：升级兼容——老库已有 total_capital 但缺 initial_capital → 保留老 total_capital，initial_capital 默认 100 万
    func test_loadSettings_existing_totalCapital_missing_initialCapital_defaults_initialCapital() throws {
        let queue = try AppDBFixture.openRaw(at: dbURL)
        try queue.write { db in
            try db.execute(sql:
                "INSERT OR REPLACE INTO settings(key, value) VALUES (?, ?)",
                arguments: ["total_capital", "234567.0"])
        }
        let s = try db.loadSettings()
        XCTAssertEqual(s.totalCapital, 234_567, accuracy: 1e-6)
        XCTAssertEqual(s.initialCapital, 1_000_000, accuracy: 1e-6)
    }

    // 用例 21：loadSettings 遇腐坏 initial_capital（0 / 负 / NaN / Infinity / 非数字）→ .dbCorrupted
    func test_loadSettings_invalid_initialCapital_throws_dbCorrupted() throws {
        let queue = try AppDBFixture.openRaw(at: dbURL)
        for bad in ["0", "-1", "NaN", "Infinity", "abc"] {
            try queue.write { db in
                try db.execute(sql:
                    "INSERT OR REPLACE INTO settings(key, value) VALUES (?, ?)",
                    arguments: ["initial_capital", bad])
            }
            XCTAssertThrowsError(try db.loadSettings(), "initial_capital=\(bad)") { err in
                guard let appErr = err as? AppError,
                      case .persistence(.dbCorrupted) = appErr else {
                    return XCTFail("期望 .persistence(.dbCorrupted) for \(bad)，实际 \(err)")
                }
            }
        }
    }

    // 用例 22：saveSettings 拒非有限或 ≤0 initialCapital
    func test_saveSettings_invalid_initialCapital_throws_internalError() throws {
        for bad in [0.0, -1.0, .nan, .infinity, -.infinity] {
            let payload = AppSettings(commissionRate: 0.0001, minCommissionEnabled: false,
                                      totalCapital: 100_000, displayMode: .system, initialCapital: bad)
            XCTAssertThrowsError(try db.saveSettings(payload), "initialCapital=\(bad)") { err in
                guard let appErr = err as? AppError,
                      case .internalError(let module, _) = appErr else {
                    return XCTFail("期望 .internalError for \(bad)，实际 \(err)")
                }
                XCTAssertTrue(module.contains("SettingsDAO"))
            }
        }
    }

    // 用例 23：resetCapital 读取自定义 initial_capital 写入 total_capital 并保留 initial_capital；若 initial_capital 腐坏则抛 .dbCorrupted
    func test_resetCapital_uses_custom_initialCapital_and_fails_on_corrupt_initialCapital() throws {
        try db.saveSettings(AppSettings(commissionRate: 0.0003, minCommissionEnabled: true,
                                        totalCapital: 123_456, displayMode: .dark, initialCapital: 500_000))
        try db.resetCapital()
        let loaded = try db.loadSettings()
        XCTAssertEqual(loaded.totalCapital, 500_000, accuracy: 1e-6)
        XCTAssertEqual(loaded.initialCapital, 500_000, accuracy: 1e-6)

        let queue = try AppDBFixture.openRaw(at: dbURL)
        try queue.write { db in
            try db.execute(sql:
                "INSERT OR REPLACE INTO settings(key, value) VALUES (?, ?)",
                arguments: ["initial_capital", "-5"])
        }
        XCTAssertThrowsError(try db.resetCapital()) { err in
            guard let appErr = err as? AppError,
                  case .persistence(.dbCorrupted) = appErr else {
                return XCTFail("期望 .persistence(.dbCorrupted)，实际 \(err)")
            }
        }
    }

    // 用例 24：repairAllToDefaults 修复腐坏 initial_capital 与 total_capital，写齐全部 5 个键
    func test_repairAllToDefaults_repairs_corrupted_initialCapital_and_writes_all_5_keys() throws {
        let queue = try AppDBFixture.openRaw(at: dbURL)
        try queue.write { db in
            try db.execute(sql: "INSERT OR REPLACE INTO settings(key, value) VALUES ('initial_capital', 'garbage')")
            try db.execute(sql: "INSERT OR REPLACE INTO settings(key, value) VALUES ('total_capital', '-1')")
        }
        try db.repairAllToDefaults()
        let loaded = try db.loadSettings()
        XCTAssertEqual(loaded, .default)
        let count: Int = try queue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM settings") ?? -1
        }
        XCTAssertEqual(count, 5)
    }

    // 用例 25：缺失 backend_base_url 时安全回落 nil
    func test_loadSettings_missing_backendBaseURL_returns_nil() throws {
        let loaded = try db.loadSettings()
        XCTAssertNil(loaded.backendBaseURL)
    }

    // 用例 26：backend_base_url 为空串或全空白时安全回落 nil（不误报 dbCorrupted）
    func test_loadSettings_empty_or_whitespace_backendBaseURL_returns_nil() throws {
        let queue = try AppDBFixture.openRaw(at: dbURL)
        for blank in ["", "   ", "\n\t "] {
            try queue.write { db in
                try db.execute(
                    sql: "INSERT OR REPLACE INTO settings(key, value) VALUES (?, ?)",
                    arguments: ["backend_base_url", blank]
                )
            }
            let loaded = try db.loadSettings()
            XCTAssertNil(loaded.backendBaseURL)
        }
    }

    // 用例 27：saveSettings + loadSettings 规范化往返，并支持覆盖更新另一有效地址
    func test_saveSettings_and_load_backendBaseURL_roundtrips_and_normalizes() throws {
        try db.saveSettings(AppSettings(
            commissionRate: 0.0002,
            minCommissionEnabled: false,
            totalCapital: 100_000,
            displayMode: .system,
            initialCapital: 100_000,
            backendBaseURL: "  https://FNOS.Tail9dc815.TS.net///  "
        ))
        let firstLoaded = try db.loadSettings()
        XCTAssertEqual(firstLoaded.backendBaseURL, "https://fnos.tail9dc815.ts.net")

        try db.saveSettings(AppSettings(
            commissionRate: 0.0002,
            minCommissionEnabled: false,
            totalCapital: 100_000,
            displayMode: .system,
            initialCapital: 100_000,
            backendBaseURL: "http://192.168.1.10:8010/"
        ))
        let secondLoaded = try db.loadSettings()
        XCTAssertEqual(secondLoaded.backendBaseURL, "http://192.168.1.10:8010")
    }

    // 用例 28：saveSettings 传 nil 删除 backend_base_url 行，表内物理行数回到 4 行
    func test_saveSettings_nil_backendBaseURL_deletes_row() throws {
        try db.saveSettings(AppSettings(
            commissionRate: 0.0002,
            minCommissionEnabled: false,
            totalCapital: 100_000,
            displayMode: .system,
            initialCapital: 100_000,
            backendBaseURL: "https://fnos.tail9dc815.ts.net"
        ))
        try db.saveSettings(AppSettings(
            commissionRate: 0.0002,
            minCommissionEnabled: false,
            totalCapital: 100_000,
            displayMode: .system,
            initialCapital: 100_000,
            backendBaseURL: nil
        ))
        let loaded = try db.loadSettings()
        XCTAssertNil(loaded.backendBaseURL)

        let queue = try AppDBFixture.openRaw(at: dbURL)
        let rowCount: Int = try queue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM settings") ?? -1
        }
        let backendRows: Int = try queue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM settings WHERE key = 'backend_base_url'") ?? -1
        }
        XCTAssertEqual(rowCount, 4)
        XCTAssertEqual(backendRows, 0)
    }

    // 用例 29：backend_base_url 非空非法串抛 .persistence(.dbCorrupted)
    func test_loadSettings_malformed_backendBaseURL_throws_dbCorrupted() throws {
        let queue = try AppDBFixture.openRaw(at: dbURL)
        for bad in ["fnos.tail9dc815.ts.net", "ftp://fnos.tail9dc815.ts.net", "http://host:99999"] {
            try queue.write { db in
                try db.execute(
                    sql: "INSERT OR REPLACE INTO settings(key, value) VALUES (?, ?)",
                    arguments: ["backend_base_url", bad]
                )
            }
            XCTAssertThrowsError(try db.loadSettings()) { err in
                guard let appErr = err as? AppError,
                      case .persistence(.dbCorrupted) = appErr else {
                    return XCTFail("期望 .persistence(.dbCorrupted) for \(bad)，实际 \(err)")
                }
            }
        }
    }

    // 用例 30：saveSettings 传非法非空 backendBaseURL 抛 .internalError(module: P4-SettingsDAO)
    func test_saveSettings_invalid_backendBaseURL_throws_internalError() throws {
        for bad in ["   ", "192.168.1.10:8010", "https://a b.com", "https://user:pass@host"] {
            let invalid = AppSettings(
                commissionRate: 0.0002,
                minCommissionEnabled: false,
                totalCapital: 100_000,
                displayMode: .system,
                initialCapital: 100_000,
                backendBaseURL: bad
            )
            XCTAssertThrowsError(try db.saveSettings(invalid)) { err in
                guard let appErr = err as? AppError,
                      case .internalError(let module, _) = appErr else {
                    return XCTFail("期望 .internalError for \(bad)，实际 \(err)")
                }
                XCTAssertTrue(module.contains("SettingsDAO"))
            }
        }
    }

    // 用例 31：resetCapital 保留自定义 backendBaseURL
    func test_resetCapital_preserves_backendBaseURL() throws {
        try db.saveSettings(AppSettings(
            commissionRate: 0.0002,
            minCommissionEnabled: false,
            totalCapital: 120_000,
            displayMode: .dark,
            initialCapital: 300_000,
            backendBaseURL: "https://fnos.tail9dc815.ts.net"
        ))
        try db.resetCapital()
        let loaded = try db.loadSettings()
        XCTAssertEqual(loaded.totalCapital, 300_000, accuracy: 1e-6)
        XCTAssertEqual(loaded.backendBaseURL, "https://fnos.tail9dc815.ts.net")
    }

    // 用例 32：repairAllToDefaults 清理 backend_base_url 键并保持 5 个默认键
    func test_repairAllToDefaults_clears_backendBaseURL() throws {
        try db.saveSettings(AppSettings(
            commissionRate: 0.0002,
            minCommissionEnabled: false,
            totalCapital: 120_000,
            displayMode: .dark,
            initialCapital: 300_000,
            backendBaseURL: "https://fnos.tail9dc815.ts.net"
        ))
        try db.repairAllToDefaults()
        let loaded = try db.loadSettings()
        XCTAssertNil(loaded.backendBaseURL)
        XCTAssertEqual(loaded, .default)

        let queue = try AppDBFixture.openRaw(at: dbURL)
        let backendRows: Int = try queue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM settings WHERE key = 'backend_base_url'") ?? -1
        }
        XCTAssertEqual(backendRows, 0)
    }

    // 用例 33：缺失 drawing_global_defaults 返回 .default
    func test_loadSettings_missing_drawingGlobalDefaults_returns_default() throws {
        let loaded = try db.loadSettings()
        XCTAssertEqual(loaded.drawingGlobalDefaults, .default)
    }

    // 用例 34：drawing_global_defaults 写入与读回往返；写回 .default 时删除行保持表行数精简
    func test_saveSettings_and_load_drawingGlobalDefaults_roundtrip_and_default_prunes_row() throws {
        var customDefaults = DrawingGlobalDefaults.default
        customDefaults.snapEnabled = false
        customDefaults.snapTargets = DrawingSnapTargets(high: false, low: true, open: true, close: false)
        customDefaults.loupeMagnification = 3.1
        customDefaults.continuousDrawingEnabled = false
        for (idx, tool) in DrawingGlobalDefaults.geometricTools.enumerated() {
            var style = DrawingGlobalDefaults.factoryDefaultStyle(for: tool)
            style.thickness = (idx % 5) + 1
            style.colorToken = idx.isMultiple(of: 2) ? .cyan : .purple
            customDefaults.setStyle(style, for: tool)
        }
        customDefaults.setTextStyle(DrawingTextDefaultStyle(fontSize: 22, textColorToken: .blue, textForm: .plain))

        try db.saveSettings(AppSettings(
            commissionRate: 0.0002,
            minCommissionEnabled: false,
            totalCapital: 100_000,
            displayMode: .dark,
            initialCapital: 100_000,
            drawingGlobalDefaults: customDefaults
        ))
        let loaded = try db.loadSettings()
        XCTAssertEqual(loaded.drawingGlobalDefaults, customDefaults)

        // 写回 .default 时清理 drawing_global_defaults 行
        try db.saveSettings(AppSettings(
            commissionRate: 0.0002,
            minCommissionEnabled: false,
            totalCapital: 100_000,
            displayMode: .dark,
            initialCapital: 100_000,
            drawingGlobalDefaults: .default
        ))
        let reloaded = try db.loadSettings()
        XCTAssertEqual(reloaded.drawingGlobalDefaults, .default)

        let queue = try AppDBFixture.openRaw(at: dbURL)
        let rowCount: Int = try queue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM settings WHERE key = 'drawing_global_defaults'") ?? -1
        }
        XCTAssertEqual(rowCount, 0)
    }

    // 用例 35：drawing_global_defaults 损坏 JSON 容错回落且不阻塞 SettingsStore 初始化与后续写入
    @MainActor
    func test_loadSettings_malformed_drawingGlobalDefaults_falls_back_without_blocking_settingsStore() async throws {
        let queue = try AppDBFixture.openRaw(at: dbURL)
        try await queue.write { db in
            try db.execute(
                sql: "INSERT OR REPLACE INTO settings(key, value) VALUES (?, ?)",
                arguments: ["drawing_global_defaults", "{corrupted_json"]
            )
        }
        let loaded = try db.loadSettings()
        XCTAssertEqual(loaded.drawingGlobalDefaults, .default)

        let store = SettingsStore(settingsDAO: db)
        XCTAssertNil(store.loadError)
        XCTAssertEqual(store.settings.drawingGlobalDefaults, .default)

        try await store.update { $0.drawingGlobalDefaults.snapEnabled = false }
        XCTAssertEqual(try db.loadSettings().drawingGlobalDefaults.snapEnabled, false)
    }

    // 用例 36：resetCapital 与 resetAllTrainingProgress 保留自定义 drawingGlobalDefaults
    func test_resetCapital_and_resetAllTrainingProgress_preserve_drawingGlobalDefaults() throws {
        var customDefaults = DrawingGlobalDefaults.default
        customDefaults.snapEnabled = false
        customDefaults.snapTargets = DrawingSnapTargets(high: false, low: false, open: false, close: true)
        customDefaults.loupeMagnification = 1.7
        var trend = DrawingGlobalDefaults.factoryDefaultStyle(for: .trend)
        trend.colorToken = .green
        customDefaults.setStyle(trend, for: .trend)

        try db.saveSettings(AppSettings(
            commissionRate: 0.0002,
            minCommissionEnabled: false,
            totalCapital: 120_000,
            displayMode: .system,
            initialCapital: 300_000,
            drawingGlobalDefaults: customDefaults
        ))

        try db.resetCapital()
        XCTAssertEqual(try db.loadSettings().drawingGlobalDefaults, customDefaults)

        try db.resetAllTrainingProgress(toCapital: 500_000)
        XCTAssertEqual(try db.loadSettings().drawingGlobalDefaults, customDefaults)
    }

    // 用例 37：repairAllToDefaults 清除 drawing_global_defaults 并恢复 .default（保持 5 默认键）
    func test_repairAllToDefaults_clears_drawingGlobalDefaults() throws {
        var customDefaults = DrawingGlobalDefaults.default
        customDefaults.snapEnabled = false
        customDefaults.snapTargets = DrawingSnapTargets(high: false, low: true, open: false, close: false)
        customDefaults.loupeMagnification = 3.4
        try db.saveSettings(AppSettings(
            commissionRate: 0.0002,
            minCommissionEnabled: false,
            totalCapital: 120_000,
            displayMode: .dark,
            initialCapital: 300_000,
            drawingGlobalDefaults: customDefaults
        ))

        try db.repairAllToDefaults()
        let loaded = try db.loadSettings()
        XCTAssertEqual(loaded, .default)

        let queue = try AppDBFixture.openRaw(at: dbURL)
        let drawingRows: Int = try queue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM settings WHERE key = 'drawing_global_defaults'") ?? -1
        }
        XCTAssertEqual(drawingRows, 0)
    }
}
