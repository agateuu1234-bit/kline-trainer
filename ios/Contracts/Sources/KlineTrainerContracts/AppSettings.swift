// Kline Trainer Swift Contracts — M0.3 TrainingSetFile & AppSettings
// Split out from AppState.swift to respect the < 500-line file_length guard.

import Foundation

// MARK: - Training Set File (NOT Codable: localURL is runtime filesystem reference; P5 CacheManager scope)

public struct TrainingSetFile: Equatable, Sendable {
    public let id: Int
    public let filename: String
    public let localURL: URL
    public let schemaVersion: Int
    public let lastAccessedAt: Int64
    public let downloadedAt: Int64
    public let contentSha256: String?

    public init(
        id: Int, filename: String, localURL: URL,
        schemaVersion: Int, lastAccessedAt: Int64, downloadedAt: Int64,
        contentSha256: String? = nil
    ) {
        self.id = id
        self.filename = filename
        self.localURL = localURL
        self.schemaVersion = schemaVersion
        self.lastAccessedAt = lastAccessedAt
        self.downloadedAt = downloadedAt
        self.contentSha256 = contentSha256
    }
}

// MARK: - App Settings (NOT Codable: stored per-field in app.sqlite settings table; P6 SettingsStore scope)

public struct AppSettings: Equatable, Sendable {
    public var commissionRate: Double
    public var minCommissionEnabled: Bool
    public var totalCapital: Double
    public var displayMode: DisplayMode
    public var initialCapital: Double
    public var backendBaseURL: String?
    public var drawingGlobalDefaults: DrawingGlobalDefaults
    public var chartIndicatorConfig: ChartIndicatorConfig
    public var periodPaneConfig: PeriodPaneConfig
    public var candleGlyphStyle: CandleGlyphStyle
    public var subChartBarStyle: SubChartBarStyle
    public var chartSkin: AppChartSkin
    public var copySanitizationMode: CopySanitizationMode
    public var multiGridLayoutConfig: MultiGridLayoutConfig
    public var padSubChartCapacityConfig: PadSubChartCapacityConfig
    public var positionPresetsConfig: TradePositionPresetsConfig

    public init(commissionRate: Double,
                minCommissionEnabled: Bool,
                totalCapital: Double,
                displayMode: DisplayMode,
                initialCapital: Double = AppSettings.defaultTotalCapital,
                backendBaseURL: String? = nil,
                drawingGlobalDefaults: DrawingGlobalDefaults = .default,
                chartIndicatorConfig: ChartIndicatorConfig = .default,
                periodPaneConfig: PeriodPaneConfig = .default,
                candleGlyphStyle: CandleGlyphStyle = .default,
                subChartBarStyle: SubChartBarStyle = .default,
                chartSkin: AppChartSkin = .default,
                copySanitizationMode: CopySanitizationMode = .default,
                multiGridLayoutConfig: MultiGridLayoutConfig = .default,
                padSubChartCapacityConfig: PadSubChartCapacityConfig = .default,
                positionPresetsConfig: TradePositionPresetsConfig = .default) {
        self.commissionRate = commissionRate
        self.minCommissionEnabled = minCommissionEnabled
        self.totalCapital = totalCapital
        self.displayMode = displayMode
        self.initialCapital = initialCapital
        self.backendBaseURL = backendBaseURL
        self.drawingGlobalDefaults = drawingGlobalDefaults.normalized()
        self.chartIndicatorConfig = chartIndicatorConfig.normalized()
        self.periodPaneConfig = periodPaneConfig.normalized()
        self.candleGlyphStyle = candleGlyphStyle
        self.subChartBarStyle = subChartBarStyle
        self.chartSkin = chartSkin
        self.copySanitizationMode = copySanitizationMode
        self.multiGridLayoutConfig = multiGridLayoutConfig
        self.padSubChartCapacityConfig = padSubChartCapacityConfig
        self.positionPresetsConfig = positionPresetsConfig.normalized()
    }
}

public extension AppSettings {
    /// 单一来源：初始/重置资金 100 万元（自定义初始资金默认值，替代原 10 万元）。
    /// AppSettings.default、loadSettings 缺键默认、resetCapital、TrainingResetPort 重置目标 统一引用，杜绝魔法数漂移。
    static let defaultTotalCapital: Double = 1_000_000
    /// 自定义初始资金允许范围（1 ~ 10000 万元 → ¥10,000 ~ ¥100,000,000）。
    static let minInitialCapital: Double = 10_000
    static let maxInitialCapital: Double = 100_000_000
    static let initialCapitalRange: ClosedRange<Double> = minInitialCapital...maxInitialCapital
}

// MARK: - Named default (Wave 2 顺位 10 引入；P6 forceResetAndReload reset 目标值)
// RFC docs/superpowers/specs/2026-06-03-wave2-pr1-baseline-h1-rfc-design.md §四：
// 含合理起始本金（非 0 资本）的命名默认值；不复用 capital 0 的 SettingsStore.zeroDefault。
public extension AppSettings {
    static let `default` = AppSettings(
        commissionRate: 0.0001,      // §6.4 佣金初始值 1（万分之一）
        minCommissionEnabled: false, // §6.4 未规定 免5 初始值；false=免5（无最低 5 元）
        totalCapital: AppSettings.defaultTotalCapital,   // 默认/重置资金 → 100 万元
        displayMode: .system,
        initialCapital: AppSettings.defaultTotalCapital,
        backendBaseURL: nil)
}
