import Foundation
@preconcurrency import GRDB
import KlineTrainerContracts

/// SettingsDAO 静态方法实现。
/// settings 表是 key-value：5 个已知 key（commission_rate / min_commission_enabled / total_capital / initial_capital / display_mode）。
enum SettingsDAOImpl {

    private static let keyCommissionRate = "commission_rate"
    private static let keyMinCommissionEnabled = "min_commission_enabled"
    private static let keyTotalCapital = "total_capital"
    private static let keyInitialCapital = "initial_capital"
    private static let keyDisplayMode = "display_mode"
    private static let keyBackendBaseURL = "backend_base_url"
    private static let keyDrawingGlobalDefaults = "drawing_global_defaults"
    private static let keyChartIndicatorConfig = "chart_indicator_config"
    private static let keyPeriodPaneConfig = "period_pane_config"
    private static let keyCandleGlyphStyle = "candle_glyph_style"
    private static let keySubChartBarStyle = "sub_chart_bar_style"
    private static let keyChartSkin = "chart_skin"
    private static let keyCopySanitizationMode = "copy_sanitization_mode"
    private static let keyMultiGridLayoutConfig = "multi_grid_layout_config"
    private static let keyPadSubChartCapacityConfig = "pad_sub_chart_capacity_config"
    private static let keyPositionPresetsConfig = "position_presets_config"

    static func loadSettings(_ db: Database) throws -> AppSettings {
        // R1 修订（codex high-2）：分 missing vs malformed 两路。
        // missing = 首次启动 → 默认（capital=100 万，其它 zero-value）
        // malformed = key 存在但 value 不可解析 → AppError.persistence(.dbCorrupted)
        //             静默回退会把损坏的 commission/capital 重置 0，影响财务计算
        let rows = try Row.fetchAll(db, sql: "SELECT key, value FROM settings")
        var dict: [String: String] = [:]
        for row in rows {
            dict[row["key"] as String] = (row["value"] as String)
        }

        let commissionRate = try parseDouble(dict[keyCommissionRate], default: 0)
        let minCommissionEnabled = try parseBool(dict[keyMinCommissionEnabled], default: false)
        let totalCapital = try parseDouble(dict[keyTotalCapital], default: AppSettings.defaultTotalCapital)
        let initialCapital = try parsePositiveDouble(dict[keyInitialCapital], default: AppSettings.defaultTotalCapital)
        let displayMode = try parseDisplayMode(dict[keyDisplayMode], default: .system)
        let backendBaseURL = try parseBackendBaseURL(dict[keyBackendBaseURL])
        let drawingGlobalDefaults = DrawingGlobalDefaults.decodeTolerant(from: dict[keyDrawingGlobalDefaults])
        let chartIndicatorConfig = ChartIndicatorConfig.decodeTolerant(from: dict[keyChartIndicatorConfig])
        let periodPaneConfig = PeriodPaneConfig.decodeTolerant(from: dict[keyPeriodPaneConfig])
        let candleGlyphStyle = CandleGlyphStyle.decodeTolerant(from: dict[keyCandleGlyphStyle])
        let subChartBarStyle = SubChartBarStyle.decodeTolerant(from: dict[keySubChartBarStyle])
        let chartSkin = AppChartSkin.decodeTolerant(from: dict[keyChartSkin])
        let copySanitizationMode = CopySanitizationMode.decodeTolerant(from: dict[keyCopySanitizationMode])
        let multiGridLayoutConfig = MultiGridLayoutConfig.decodeTolerant(from: dict[keyMultiGridLayoutConfig])
        let padSubChartCapacityConfig = PadSubChartCapacityConfig.decodeTolerant(from: dict[keyPadSubChartCapacityConfig])
        let positionPresetsConfig = TradePositionPresetsConfig.decodeTolerant(from: dict[keyPositionPresetsConfig])

        return AppSettings(commissionRate: commissionRate,
                           minCommissionEnabled: minCommissionEnabled,
                           totalCapital: totalCapital,
                           displayMode: displayMode,
                           initialCapital: initialCapital,
                           backendBaseURL: backendBaseURL,
                           drawingGlobalDefaults: drawingGlobalDefaults,
                           chartIndicatorConfig: chartIndicatorConfig,
                           periodPaneConfig: periodPaneConfig,
                           candleGlyphStyle: candleGlyphStyle,
                           subChartBarStyle: subChartBarStyle,
                           chartSkin: chartSkin,
                           copySanitizationMode: copySanitizationMode,
                           multiGridLayoutConfig: multiGridLayoutConfig,
                           padSubChartCapacityConfig: padSubChartCapacityConfig,
                           positionPresetsConfig: positionPresetsConfig)
    }

    private static func parseDouble(_ raw: String?, default def: Double) throws -> Double {
        guard let raw = raw else { return def }       // missing → default
        guard let v = Double(raw), v.isFinite, v >= 0 else {  // present but malformed / NaN / inf / negative → corrupt
            // R2 修订（codex med-3）：拒 NaN / +inf / -inf —— 这些值会污染 commission/capital 计算
            // R-plan-6-1：commission_rate 与 total_capital 均非负量；负值=腐坏，靠 reset 恢复。
            throw AppError.persistence(.dbCorrupted)
        }
        return v
    }

    private static func parsePositiveDouble(_ raw: String?, default def: Double) throws -> Double {
        guard let raw = raw else { return def }
        guard let v = Double(raw), v.isFinite, v > 0 else {
            throw AppError.persistence(.dbCorrupted)
        }
        return v
    }

    private static func parseBool(_ raw: String?, default def: Bool) throws -> Bool {
        guard let raw = raw else { return def }
        switch raw {
        case "true": return true
        case "false": return false
        default: throw AppError.persistence(.dbCorrupted)
        }
    }

    private static func parseDisplayMode(_ raw: String?, default def: DisplayMode) throws -> DisplayMode {
        guard let raw = raw else { return def }
        guard let m = DisplayMode(rawValue: raw) else {
            throw AppError.persistence(.dbCorrupted)
        }
        return m
    }

    private static func parseBackendBaseURL(_ raw: String?) throws -> String? {
        guard let raw else { return nil }
        switch BackendURLConfig.validate(raw) {
        case .empty:
            return nil
        case .valid(let url, _):
            return url.absoluteString
        case .invalid:
            throw AppError.persistence(.dbCorrupted)
        }
    }

    private static func validateBackendBaseURLForSave(_ raw: String?) throws -> String? {
        guard let raw else { return nil }
        guard case .valid(let url, _) = BackendURLConfig.validate(raw) else {
            throw AppError.internalError(
                module: "P4-SettingsDAO",
                detail: "saveSettings refused: backendBaseURL invalid"
            )
        }
        return url.absoluteString
    }

    private static func validateNumericSettingsForSave(_ s: AppSettings) throws {
        // R2 修订（codex med-3）：拒入参为 NaN / inf 的 commission/capital，避免毒入 DB
        // R-plan-6-1：同时拒负值（commission 与 capital 均为非负量）。
        guard s.commissionRate.isFinite, s.commissionRate >= 0 else {
            throw AppError.internalError(
                module: "P4-SettingsDAO",
                detail: "saveSettings refused: commissionRate invalid (\(s.commissionRate))")
        }
        guard s.totalCapital.isFinite, s.totalCapital >= 0 else {
            throw AppError.internalError(
                module: "P4-SettingsDAO",
                detail: "saveSettings refused: totalCapital invalid (\(s.totalCapital))")
        }
        guard s.initialCapital.isFinite, s.initialCapital > 0 else {
            throw AppError.internalError(
                module: "P4-SettingsDAO",
                detail: "saveSettings refused: initialCapital invalid (\(s.initialCapital))")
        }
    }

    static func saveSettings(_ db: Database, settings s: AppSettings) throws {
        try validateNumericSettingsForSave(s)
        let normalizedBackendBaseURL = try validateBackendBaseURLForSave(s.backendBaseURL)
        let pairs: [(String, String)] = [
            (keyCommissionRate, String(s.commissionRate)),
            (keyMinCommissionEnabled, s.minCommissionEnabled ? "true" : "false"),
            (keyInitialCapital, String(s.initialCapital)),
            (keyDisplayMode, s.displayMode.rawValue)
            // R-plan-22-1：不再写 total_capital（单写者经 setTotalCapital / finalize / reset / repairAllToDefaults）
        ]
        for (k, v) in pairs {
            try db.execute(sql:
                "INSERT OR REPLACE INTO settings(key, value) VALUES (?, ?)",
                arguments: [k, v])
        }
        if let normalizedBackendBaseURL {
            try db.execute(
                sql: "INSERT OR REPLACE INTO settings(key, value) VALUES (?, ?)",
                arguments: [keyBackendBaseURL, normalizedBackendBaseURL]
            )
        } else {
            try db.execute(
                sql: "DELETE FROM settings WHERE key = ?",
                arguments: [keyBackendBaseURL]
            )
        }
        try saveDefaultableSettings(db, settings: s)
    }

    private static func saveDefaultableSettings(_ db: Database, settings s: AppSettings) throws {
        try saveDefaultableJSONSetting(
            db, key: keyDrawingGlobalDefaults, value: s.drawingGlobalDefaults.normalized(),
            defaultValue: .default, encode: { $0.encodeJSONString() }
        )
        try saveDefaultableJSONSetting(
            db, key: keyChartIndicatorConfig, value: s.chartIndicatorConfig.normalized(),
            defaultValue: .default, encode: { $0.encodeJSONString() }
        )
        try saveDefaultableJSONSetting(
            db, key: keyPeriodPaneConfig, value: s.periodPaneConfig.normalized(),
            defaultValue: .default, encode: { $0.encodeJSONString() }
        )
        try saveDefaultableJSONSetting(
            db, key: keyMultiGridLayoutConfig, value: s.multiGridLayoutConfig,
            defaultValue: .default, encode: { $0.encodeJSONString() }
        )
        try saveDefaultableJSONSetting(
            db, key: keyPadSubChartCapacityConfig, value: s.padSubChartCapacityConfig,
            defaultValue: .default, encode: { $0.encodeJSONString() }
        )
        try saveDefaultableJSONSetting(
            db, key: keyPositionPresetsConfig, value: s.positionPresetsConfig.normalized(),
            defaultValue: .default, encode: { $0.encodeJSONString() }
        )
        try saveDefaultableStyleSettings(db, settings: s)
    }

    private static func saveDefaultableStyleSettings(_ db: Database, settings s: AppSettings) throws {
        try saveDefaultableJSONSetting(
            db, key: keyCandleGlyphStyle, value: s.candleGlyphStyle,
            defaultValue: .default, encode: { $0.rawValue }
        )
        try saveDefaultableJSONSetting(
            db, key: keySubChartBarStyle, value: s.subChartBarStyle,
            defaultValue: .default, encode: { $0.rawValue }
        )
        try saveDefaultableJSONSetting(
            db, key: keyChartSkin, value: s.chartSkin,
            defaultValue: .default, encode: { $0.rawValue }
        )
        try saveDefaultableJSONSetting(
            db, key: keyCopySanitizationMode, value: s.copySanitizationMode,
            defaultValue: .default, encode: { $0.rawValue }
        )
    }

    private static func saveDefaultableJSONSetting<T: Equatable>(
        _ db: Database,
        key: String,
        value: T,
        defaultValue: T,
        encode: (T) -> String?
    ) throws {
        if value == defaultValue {
            try db.execute(
                sql: "DELETE FROM settings WHERE key = ?",
                arguments: [key]
            )
        } else if let encoded = encode(value) {
            try db.execute(
                sql: "INSERT OR REPLACE INTO settings(key, value) VALUES (?, ?)",
                arguments: [key, encoded]
            )
        }
    }

    /// 遗留 capital-only 重置（协议兼容；当前 UI 改用 TrainingResetPort 全量重置）。
    /// 读取用户自定义 initial_capital（缺失则回退 defaultTotalCapital）写回 total_capital。
    static func resetCapital(_ db: Database) throws {
        let raw = try String.fetchOne(
            db,
            sql: "SELECT value FROM settings WHERE key = ?",
            arguments: [keyInitialCapital]
        )
        let target = try parsePositiveDouble(raw, default: AppSettings.defaultTotalCapital)
        try db.execute(sql:
            "INSERT OR REPLACE INTO settings(key, value) VALUES (?, ?)",
            arguments: [keyTotalCapital, String(target)])
    }

    /// 参数化写 total_capital（供 TrainingResetPort / finalize 原子事务复用；不改其它 key）。
    static func setTotalCapital(_ db: Database, _ value: Double) throws {
        guard value.isFinite, value >= 0 else {       // R-plan-13-1：权威资金不得为负
            throw AppError.internalError(
                module: "P4-SettingsDAO",
                detail: "setTotalCapital refused: value invalid (\(value))")
        }
        try db.execute(sql:
            "INSERT OR REPLACE INTO settings(key, value) VALUES (?, ?)",
            arguments: [keyTotalCapital, String(value)])
    }

    /// 参数化写 initial_capital（供 updateInitialCapitalAndResetTrainingProgress 原子事务复用）。
    static func setInitialCapital(_ db: Database, _ value: Double) throws {
        guard value.isFinite, AppSettings.initialCapitalRange.contains(value) else {
            throw AppError.internalError(
                module: "P4-SettingsDAO",
                detail: "setInitialCapital refused: value invalid (\(value))")
        }
        try db.execute(sql:
            "INSERT OR REPLACE INTO settings(key, value) VALUES (?, ?)",
            arguments: [keyInitialCapital, String(value)])
    }

    /// 读取健康 initial_capital，若缺失或损坏则返回默认初始资金（保留其它设置键）。
    static func loadInitialCapitalOrDefault(_ db: Database) throws -> Double {
        let raw = try String.fetchOne(
            db,
            sql: "SELECT value FROM settings WHERE key = ?",
            arguments: [keyInitialCapital]
        )
        guard let raw, let v = Double(raw), v.isFinite, v > 0 else {
            return AppSettings.defaultTotalCapital
        }
        return v
    }

    /// R-plan-24-1：腐坏恢复用——把**全部**键写默认（含 total_capital=默认 10 万，绕开 saveSettings 单写者豁免）。
    /// **仅** SettingsStore.forceResetAndReload 调用；不走偏好竞态路径（saveSettings 不写 total_capital，
    /// 单靠它修不掉腐坏/负 total_capital）。
    static func repairAllToDefaults(_ db: Database) throws {
        let d = AppSettings.default
        let pairs: [(String, String)] = [
            (keyCommissionRate, String(d.commissionRate)),
            (keyMinCommissionEnabled, d.minCommissionEnabled ? "true" : "false"),
            (keyTotalCapital, String(d.totalCapital)),
            (keyInitialCapital, String(d.initialCapital)),
            (keyDisplayMode, d.displayMode.rawValue)
        ]
        for (k, v) in pairs {
            try db.execute(sql:
                "INSERT OR REPLACE INTO settings(key, value) VALUES (?, ?)",
                arguments: [k, v])
        }
        try deleteSettingsKeys(db, keys: [
            keyBackendBaseURL,
            keyDrawingGlobalDefaults,
            keyChartIndicatorConfig,
            keyPeriodPaneConfig,
            keyCandleGlyphStyle,
            keySubChartBarStyle,
            keyChartSkin,
            keyCopySanitizationMode,
            keyMultiGridLayoutConfig,
            keyPadSubChartCapacityConfig,
            keyPositionPresetsConfig
        ])
    }

    private static func deleteSettingsKeys(_ db: Database, keys: [String]) throws {
        for key in keys {
            try db.execute(
                sql: "DELETE FROM settings WHERE key = ?",
                arguments: [key]
            )
        }
    }
}
