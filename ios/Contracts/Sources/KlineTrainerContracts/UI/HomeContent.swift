// ios/Contracts/Sources/KlineTrainerContracts/UI/HomeContent.swift
// Spec: kline_trainer_plan_v1.5.md §6.1 + docs/superpowers/specs/2026-12-04-home-settings-cache-ui-upgrade-design.md §4.1
//
// 平台无关纯值类型：把训练统计 / 历史记录 / 按钮态 / 缓存态格式化成 HomeView 显示用字符串与语义标志。
// 平台守卫：仅 import Foundation，不 import SwiftUI/UIKit —— host swift test 全测。
// 格式化全部自包含（不复用 SettlementContent / SettingsPanelContent，沿用 U6 D4「避免 sibling UI content 耦合」）。

import Foundation

/// 盈亏色语义（view 映射红/绿/默认，Content 不含颜色）。
public enum ProfitSign: Equatable, Sendable {
    case positive, negative, zero
}

/// Home 待恢复/待重投单槽状态（schema3 损坏时展示诊断原因与精确 CAS，不静默回退）。
public enum PendingSlotDisplayState: Equatable, Sendable {
    case empty
    case resumable
    case corrupt(reason: String, casToken: PendingSlotCASToken)
}

/// 历史列表筛选状态（§4.1.1）。
public enum HomeHistoryFilter: String, Equatable, Sendable, CaseIterable {
    case all
    case profit
    case loss
    case active
    case reviewed

    public var label: String {
        switch self {
        case .all: return "全部"
        case .profit: return "盈利"
        case .loss: return "亏损"
        case .active: return "进行中"
        case .reviewed: return "已复盘"
        }
    }
}

/// 首页可选展示配置（§4.1.2，控制构造器参数 <= 6）。
public struct HomeContentOptions: Equatable, Sendable {
    public let initialCapital: Double
    public let availableCacheCount: Int?
    public let hasConfigError: Bool
    public let activeEpochTitle: String?
    public let archivedEpochCount: Int
    public let isBalanceAvailable: Bool

    public init(
        initialCapital: Double = AppSettings.defaultTotalCapital,
        availableCacheCount: Int? = nil,
        hasConfigError: Bool = false,
        activeEpochTitle: String? = nil,
        archivedEpochCount: Int = 0,
        isBalanceAvailable: Bool = true
    ) {
        self.initialCapital = initialCapital
        self.availableCacheCount = availableCacheCount
        self.hasConfigError = hasConfigError
        self.activeEpochTitle = activeEpochTitle
        self.archivedEpochCount = archivedEpochCount
        self.isBalanceAvailable = isBalanceAvailable
    }
}

/// 首页会话与缓存上下文（§4.1.2，控制构造器参数 <= 6）。
public struct HomeSessionContext: Equatable, Sendable {
    public let hasPending: Bool
    public let hasCachedSets: Bool
    public let replaySlotRecordId: Int64?
    public let reviewMarkers: [Int64: ReviewMarker]
    public let pendingTrainingState: PendingSlotDisplayState
    public let pendingReplayState: PendingSlotDisplayState

    public init(
        hasPending: Bool,
        hasCachedSets: Bool,
        replaySlotRecordId: Int64?,
        reviewMarkers: [Int64: ReviewMarker],
        pendingTrainingState: PendingSlotDisplayState? = nil,
        pendingReplayState: PendingSlotDisplayState = .empty
    ) {
        let resolvedTraining = pendingTrainingState ?? (hasPending ? .resumable : .empty)
        self.hasPending = (resolvedTraining == .resumable)
        self.hasCachedSets = hasCachedSets
        self.replaySlotRecordId = replaySlotRecordId
        self.reviewMarkers = reviewMarkers
        self.pendingTrainingState = resolvedTraining
        self.pendingReplayState = pendingReplayState
    }
}

/// 单条历史记录的显示快照（§6.1.3 + §4.1.2）。
public struct HomeHistoryRow: Identifiable, Equatable, Sendable {
    public let id: Int64              // 已解包非 nil（D12）。SwiftUI 身份 + onSelectRecord 回传
    public let dateTime: String       // "2024-03-15 20:00"
    public let stock: String          // "贵州茅台（600519）"
    public let stockName: String      // "贵州茅台"
    public let stockCode: String      // "600519"
    public let startMonth: String     // "2021年08月"
    public let totalCapital: String   // "¥ 102,345.67"（起始资金，守住既有 HomeContentTests.rowFields）
    public let settledCapital: String // "¥ 104,691.34"（结算资金 max(0, totalCapital + profit)）
    public let profitAndRate: String  // "¥ 2,345.67（2.34%）"（无正负号）
    public let sign: ProfitSign
    public let replayInProgress: Bool     // Task 11：该记录是否占用 replay 续局单槽（"再次训练中"）
    public let reviewMarker: ReviewMarker // Task 11：复盘存档标记（"复盘中"/"已复盘"，与 replayInProgress 正交）
}

public struct HomeContent: Equatable, Sendable {
    /// 盲测隐私保护：续局按钮副标题严禁暴露股票名称、代码、文件名或时间区间。
    public static let anonymousResumeSubtitle = "有未完成对局 · 点击继续训练"

    /// 资产与列表隐私遮罩静态常量（§4.1.2）。
    public enum PrivacyMask {
        public static let balance = "¥ ••••••••"
        public static let delta = "••••"
        public static let rate = "•••%"
        public static let rowProfitAndRate = "••••••"
        public static let rowCapital = "¥ ••••••"
    }

    // 统计栏 §6.1.1 + 资产卡 §4.1.2 + 期次上下文
    public let totalSessions: String
    public let winRate: String
    public let configuredCapital: Double
    public let totalCapital: String
    public let initialCapitalShort: String
    public let capitalDeltaText: String
    public let capitalDeltaSign: ProfitSign
    public let cumulativeReturnRateText: String
    public let cumulativeReturnSign: ProfitSign
    public let activeEpochBadgeText: String?
    public let archivedEpochCount: Int
    public let isBalanceAvailable: Bool
    public var hasArchivedEpochs: Bool { archivedEpochCount > 0 }
    public var isCapitalExhausted: Bool {
        isBalanceAvailable && configuredCapital.isFinite && configuredCapital <= 0 && !hasConfigError
    }
    // 按钮与缓存态 §6.1.2 + §4.1.2
    public let primaryActionLabel: String
    public let primaryActionSubtitle: String
    public let isResuming: Bool
    public let pendingTrainingState: PendingSlotDisplayState
    public let pendingReplayState: PendingSlotDisplayState
    public let hasCachedSets: Bool
    public let availableCacheCount: Int
    public let cachePillText: String
    public let shouldShowEmptyCacheGuide: Bool
    public let hasConfigError: Bool
    // 走势与历史列表 §6.1.3 + §4.1.2
    public let sparkline: HomeSparkline
    public let rows: [HomeHistoryRow]
    public let isHistoryEmpty: Bool

    /// 主 6 参构造器（§4.1.2，遵守 function_parameter_count <= 6 守卫）。
    public init(statistics: (totalCount: Int, winCount: Int, currentCapital: Double),
                configuredCapital: Double,
                records: [TrainingRecord],
                sessionContext: HomeSessionContext,
                options: HomeContentOptions = HomeContentOptions(),
                timeZone: TimeZone = .current) {
        let safeConfigured = options.hasConfigError
            ? 0
            : (configuredCapital.isFinite ? max(0, configuredCapital) : configuredCapital)
        self.configuredCapital = safeConfigured
        let trimmedBadge = options.activeEpochTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.activeEpochBadgeText = (trimmedBadge?.isEmpty == false) ? trimmedBadge : nil
        self.archivedEpochCount = max(0, options.archivedEpochCount)
        self.isBalanceAvailable = options.isBalanceAvailable
        self.totalSessions = "\(statistics.totalCount) 局"
        self.winRate = Self.formatWinRate(winCount: statistics.winCount, totalCount: statistics.totalCount)
        let hero = Self.resolveHeroDisplayMetrics(
            isBalanceAvailable: options.isBalanceAvailable,
            recordsEmpty: records.isEmpty,
            safeConfigured: safeConfigured,
            configuredCapital: configuredCapital,
            initialCapital: options.initialCapital
        )
        self.totalCapital = hero.totalCapital
        self.initialCapitalShort = Self.formatInitialCapitalWanShort(options.initialCapital)
        self.capitalDeltaText = hero.capitalMetrics.deltaText
        self.capitalDeltaSign = hero.capitalMetrics.deltaSign
        self.cumulativeReturnRateText = hero.capitalMetrics.returnText
        self.cumulativeReturnSign = hero.capitalMetrics.returnSign

        let cacheCount = max(0, options.availableCacheCount ?? (sessionContext.hasCachedSets ? 1 : 0))
        self.pendingTrainingState = sessionContext.pendingTrainingState
        self.pendingReplayState = sessionContext.pendingReplayState
        self.isResuming = (sessionContext.pendingTrainingState == .resumable)
        self.hasCachedSets = sessionContext.hasCachedSets
        self.availableCacheCount = cacheCount
        self.cachePillText = cacheCount > 0 ? "\(cacheCount) 组可用" : "无缓存"
        switch sessionContext.pendingTrainingState {
        case .resumable:
            self.primaryActionLabel = "继续训练"
            self.primaryActionSubtitle = Self.anonymousResumeSubtitle
        case .corrupt(let reason, _):
            self.primaryActionLabel = "待恢复存档异常"
            self.primaryActionSubtitle = DisplayTextSanitizer.sanitize(reason)
        case .empty:
            self.primaryActionLabel = "开始训练"
            self.primaryActionSubtitle = Self.resolvePrimaryActionSubtitle(
                isResuming: false,
                hasCachedSets: sessionContext.hasCachedSets,
                availableCacheCount: cacheCount)
        }
        self.shouldShowEmptyCacheGuide = (sessionContext.pendingTrainingState == .empty) && !sessionContext.hasCachedSets
        self.hasConfigError = options.hasConfigError

        self.sparkline = HomeSparkline.build(from: records)
        self.rows = Self.buildSortedRows(records: records, sessionContext: sessionContext, timeZone: timeZone)
        self.isHistoryEmpty = self.rows.isEmpty
    }

    /// 向后兼容 8 参构造器（保留既有签名零改动，内部转发至 6 参构造器）。
    public init(statistics: (totalCount: Int, winCount: Int, currentCapital: Double),
                configuredCapital: Double,
                records: [TrainingRecord],
                hasPending: Bool,
                hasCachedSets: Bool,
                replaySlotRecordId: Int64?,
                reviewMarkers: [Int64: ReviewMarker],
                timeZone: TimeZone = .current) {
        self.init(
            statistics: statistics,
            configuredCapital: configuredCapital,
            records: records,
            sessionContext: HomeSessionContext(
                hasPending: hasPending,
                hasCachedSets: hasCachedSets,
                replaySlotRecordId: replaySlotRecordId,
                reviewMarkers: reviewMarkers),
            options: HomeContentOptions(),
            timeZone: timeZone)
    }

    /// 纯函数过滤历史行（保持 `rows` 既有倒序）。
    public func filteredRows(for filter: HomeHistoryFilter) -> [HomeHistoryRow] {
        switch filter {
        case .all:
            return rows
        case .profit:
            return rows.filter { $0.sign == .positive }
        case .loss:
            return rows.filter { $0.sign == .negative }
        case .active:
            return rows.filter { $0.replayInProgress || $0.reviewMarker == .inProgress }
        case .reviewed:
            return rows.filter { $0.reviewMarker == .saved }
        }
    }

    // MARK: - 内部装配辅助

    private struct HeroDisplayMetrics {
        let totalCapital: String
        let capitalMetrics: CapitalMetrics
    }

    private static func resolveHeroDisplayMetrics(
        isBalanceAvailable: Bool,
        recordsEmpty: Bool,
        safeConfigured: Double,
        configuredCapital: Double,
        initialCapital: Double
    ) -> HeroDisplayMetrics {
        guard isBalanceAvailable, configuredCapital.isFinite, initialCapital.isFinite else {
            return HeroDisplayMetrics(
                totalCapital: "—",
                capitalMetrics: CapitalMetrics(deltaText: "—", deltaSign: .zero, returnText: "—", returnSign: .zero)
            )
        }
        let totalCap = (recordsEmpty && safeConfigured.isFinite && safeConfigured <= 0)
            ? "¥ 0.00"
            : formatCapital(configuredCapital)
        let metrics = (recordsEmpty && safeConfigured.isFinite && safeConfigured <= 0)
            ? CapitalMetrics(deltaText: "¥ 0.00", deltaSign: .zero, returnText: "0.00%", returnSign: .zero)
            : computeCapitalMetrics(configured: configuredCapital, initial: initialCapital)
        return HeroDisplayMetrics(totalCapital: totalCap, capitalMetrics: metrics)
    }

    private struct CapitalMetrics {
        let deltaText: String
        let deltaSign: ProfitSign
        let returnText: String
        let returnSign: ProfitSign
    }

    private static func computeCapitalMetrics(configured: Double, initial: Double) -> CapitalMetrics {
        guard configured.isFinite, initial.isFinite else {
            return CapitalMetrics(deltaText: "—", deltaSign: .zero, returnText: "—", returnSign: .zero)
        }
        let rawDelta = configured - initial
        let deltaText = rawDelta.isFinite ? formatUnsignedCapital(rawDelta) : "—"
        let deltaSign = rawDelta.isFinite ? profitSign(rawDelta) : .zero

        guard initial > 0 else {
            return CapitalMetrics(deltaText: deltaText, deltaSign: deltaSign, returnText: "0.00%", returnSign: .zero)
        }
        let ratio = rawDelta / initial
        guard ratio.isFinite, (abs(ratio) * 100).isFinite else {
            return CapitalMetrics(deltaText: deltaText, deltaSign: deltaSign, returnText: "—", returnSign: .zero)
        }
        return CapitalMetrics(
            deltaText: deltaText,
            deltaSign: deltaSign,
            returnText: formatUnsignedPercent(ratio),
            returnSign: profitSign(ratio))
    }

    private static func resolvePrimaryActionSubtitle(
        isResuming: Bool,
        hasCachedSets: Bool,
        availableCacheCount: Int
    ) -> String {
        if isResuming { return anonymousResumeSubtitle }
        if hasCachedSets { return "随机抽取真实 K 线 · 本地库存 \(availableCacheCount) 组" }
        return "请先从飞牛 NAS 下载离线训练组缓存后开始训练"
    }

    private static func buildSortedRows(
        records: [TrainingRecord],
        sessionContext: HomeSessionContext,
        timeZone: TimeZone
    ) -> [HomeHistoryRow] {
        let valid: [(id: Int64, record: TrainingRecord)] = records.compactMap { record in
            record.id.map { (id: $0, record: record) }
        }
        let sorted = valid.sorted { lhs, rhs in
            lhs.record.createdAt != rhs.record.createdAt
                ? lhs.record.createdAt > rhs.record.createdAt
                : lhs.id > rhs.id
        }
        return sorted.map {
            makeRow(id: $0.id, record: $0.record, timeZone: timeZone,
                    replayInProgress: $0.id == sessionContext.replaySlotRecordId,
                    reviewMarker: sessionContext.reviewMarkers[$0.id] ?? .none)
        }
    }

    // MARK: - 纯格式化 static 函数（自包含）

    /// D2/D7：胜率整数百分比。totalCount==0 → "—"（U+2014）。否则 winCount/totalCount×100，
    /// `.rounded()` = `.toNearestOrAwayFromZero`（半数远离零）。
    static func formatWinRate(winCount: Int, totalCount: Int) -> String {
        guard totalCount > 0 else { return "—" }
        let pct = (Double(winCount) / Double(totalCount) * 100).rounded()
        return "\(Int(pct))%"
    }

    /// D3：¥ + 一空格 + POSIX 千分位 + 强制 2 位小数（非有限返回 "—"）。
    static func formatCapital(_ value: Double) -> String {
        guard value.isFinite else { return "—" }
        return "¥ \(groupedDecimal(value))"
    }

    /// §4.1.1：无符号 ¥ 金额（用于较初始资金差额）。
    public static func formatUnsignedCapital(_ value: Double) -> String {
        guard value.isFinite else { return "—" }
        return "¥ \(groupedDecimal(abs(value)))"
    }

    /// §4.1.1：无符号百分比（用于累计收益率胶囊，不含 `+`/`-` 与箭头符号）。
    public static func formatUnsignedPercent(_ ratio: Double) -> String {
        guard ratio.isFinite, (abs(ratio) * 100).isFinite else { return "—" }
        return String(format: "%.2f%%", abs(ratio) * 100)
    }

    /// §4.1.1：初始资金紧凑显示：≥1 万元走 POSIX 万元缩写（maxFractionDigits = 2，去尾零）；
    /// < 1 万元正数按人民币元精确展示（如 ¥ 8.00）；<=0 或非有限值维持 `"0 万"`。
    public static func formatInitialCapitalWanShort(_ yuan: Double) -> String {
        guard yuan.isFinite, yuan > 0 else { return "0 万" }
        if yuan < AppSettings.minInitialCapital {
            return formatCapital(yuan)
        }
        let wan = yuan / 10_000
        let fmt = NumberFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.numberStyle = .decimal
        fmt.usesGroupingSeparator = false
        fmt.decimalSeparator = "."
        fmt.minimumFractionDigits = 0
        fmt.maximumFractionDigits = 2
        let num = fmt.string(from: NSNumber(value: wan)) ?? "0"
        return "\(num) 万"
    }

    /// POSIX 千分位 + 2 位小数（无 ¥）。Locale 中性（强制英文逗号），NaN/Inf 兜底 %.2f。
    static func groupedDecimal(_ value: Double) -> String {
        let fmt = NumberFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.numberStyle = .decimal
        fmt.usesGroupingSeparator = true
        fmt.groupingSeparator = ","
        fmt.decimalSeparator = "."
        fmt.roundingMode = .halfUp
        fmt.minimumFractionDigits = 2
        fmt.maximumFractionDigits = 2
        return fmt.string(from: NSNumber(value: value)) ?? String(format: "%.2f", value)
    }

    /// D4：name（code），全角括号 U+FF08/U+FF09。
    static func formatStock(name: String, code: String) -> String {
        "\(name)（\(code)）"
    }

    /// 年 + 零填充月 + "月"。
    static func formatStartMonth(year: Int, month: Int) -> String {
        "\(year)年\(String(format: "%02d", month))月"
    }

    /// D5：epoch 秒 → "yyyy-MM-dd HH:mm"，POSIX locale + 注入 timeZone。
    static func formatDateTime(epochSeconds: Int64, timeZone: TimeZone) -> String {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.timeZone = timeZone
        fmt.dateFormat = "yyyy-MM-dd HH:mm"
        return fmt.string(from: Date(timeIntervalSince1970: TimeInterval(epochSeconds)))
    }

    /// §4.1.1：无正负号盈亏与收益率："¥ 金额（rate%）"。`-0.0` 归零且无符号；非有限或百分比溢出返回 "—"。
    public static func formatProfitAndRate(profit: Double, returnRate: Double) -> String {
        guard profit.isFinite, returnRate.isFinite, (abs(returnRate) * 100).isFinite else {
            return "—"
        }
        let profitPart = "¥ \(groupedDecimal(abs(profit)))"
        let ratePart = "\(String(format: "%.2f", abs(returnRate) * 100))%"
        return "\(profitPart)（\(ratePart)）"
    }

    /// §4.1.2：结算资金（优先读取权威 `resolvedClosingCash()`；不可用/非有限返回 `"—"`）。
    static func formatSettledCapital(record: TrainingRecord) -> String {
        guard let closing = try? record.resolvedClosingCash() else { return "—" }
        return formatCapital(closing)
    }

    static func formatSettledCapital(totalCapital: Double, profit: Double) -> String {
        guard totalCapital.isFinite, profit.isFinite else { return "—" }
        let settled = max(0, totalCapital + profit)
        guard settled.isFinite else { return "—" }
        return formatCapital(settled)
    }

    /// D9：色语义据 profit（非 returnRate）。-0.0 或非有限值落 .zero。
    static func profitSign(_ profit: Double) -> ProfitSign {
        if profit > 0 { return .positive }
        if profit < 0 { return .negative }
        return .zero
    }

    /// 从已解包 id + TrainingRecord 组装历史行显示快照（D12：id 已由 compactMap 过滤非 nil）。
    static func makeRow(id: Int64, record: TrainingRecord, timeZone: TimeZone,
                        replayInProgress: Bool, reviewMarker: ReviewMarker) -> HomeHistoryRow {
        HomeHistoryRow(
            id: id,
            dateTime: formatDateTime(epochSeconds: record.createdAt, timeZone: timeZone),
            stock: formatStock(name: record.stockName, code: record.stockCode),
            stockName: record.stockName,
            stockCode: record.stockCode,
            startMonth: formatStartMonth(year: record.startYear, month: record.startMonth),
            totalCapital: formatCapital(record.totalCapital),
            settledCapital: formatSettledCapital(record: record),
            profitAndRate: formatProfitAndRate(profit: record.profit, returnRate: record.returnRate),
            sign: profitSign(record.profit),
            replayInProgress: replayInProgress,
            reviewMarker: reviewMarker)
    }
}
