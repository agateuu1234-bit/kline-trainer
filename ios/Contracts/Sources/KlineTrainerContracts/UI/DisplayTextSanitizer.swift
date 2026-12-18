// Kline Trainer Swift Contracts — 统一界面术语映射词典
// WP-A3：仅在 `skin != .normal && mode == .neutralTerms` 时启用中性统计术语；`skin == .normal` 恒逐字返回基线文案。

import Foundation

/// 平台无关、只读纯值界面术语映射器（仅 `import Foundation`）。
public struct DisplayTextSanitizer: Equatable, Hashable, Sendable {
    public let skin: AppChartSkin
    public let mode: CopySanitizationMode

    public init(skin: AppChartSkin = .default, mode: CopySanitizationMode = .default) {
        self.skin = skin
        self.mode = mode
    }

    /// 仅当 `skin != .normal && mode == .neutralTerms` 时为 `true`。
    public var usesNeutralTerms: Bool {
        mode.isNeutralTermsActive(for: skin)
    }

    // MARK: - 顶栏与资产概览

    public func targetDisplay(stockName: String?, stockCode: String?) -> String {
        if let name = stockName, !name.isEmpty, let code = stockCode, !code.isEmpty {
            return "\(name)（\(code)）"
        }
        return usesNeutralTerms ? "样本序列 · 盲测" : "训练标的 · 盲测"
    }

    public var topBarTotalCapitalLabel: String { usesNeutralTerms ? "累计值" : "总资金" }
    public var topBarAverageCostLabel: String { usesNeutralTerms ? "基准值" : "成本/股" }
    public var topBarCompactCostLabel: String { usesNeutralTerms ? "基准值" : "成本" }
    public var topBarSharesLabel: String { usesNeutralTerms ? "份数" : "股数" }
    public var topBarPositionLabel: String { usesNeutralTerms ? "权重" : "仓位" }
    public var topBarSessionPnLLabel: String { usesNeutralTerms ? "净偏" : "本局盈亏" }
    public var topBarCompactPnLLabel: String { usesNeutralTerms ? "净偏" : "盈亏" }

    public var topBarPeriodAccessibilityLabel: String { usesNeutralTerms ? "当前周期" : "本局周期" }
    public var topBarEndTrainingAccessibilityLabel: String { usesNeutralTerms ? "结束采样" : "结束本局" }
    public var topBarEndReviewAccessibilityLabel: String { usesNeutralTerms ? "结束回溯" : "结束复盘" }
    public var appearanceButtonAccessibilityLabel: String { "外观设置" }

    public func topBarPositionText(tier: Int?) -> String {
        guard let tier else { return "\(topBarPositionLabel) —" }
        return "\(topBarPositionLabel) \(tier)/5"
    }

    public func formatCurrencyInt(_ groupedBody: String) -> String {
        usesNeutralTerms ? groupedBody : "¥\(groupedBody)"
    }

    public func formatSignedCurrencyInt(sign: String, groupedAbsBody: String) -> String {
        usesNeutralTerms ? "\(sign)\(groupedAbsBody)" : "\(sign)¥\(groupedAbsBody)"
    }

    // MARK: - 交易动作底栏

    public static func formatQuotedPriceBody(_ price: Double) -> String? {
        guard price.isFinite, price >= 0 else { return nil }
        let normalized = (price == 0) ? 0.0 : price
        let posix = Locale(identifier: "en_US_POSIX")
        if (normalized > 0 && normalized < 0.005) || normalized >= 1_000_000 {
            return String(format: "%.2e", normalized)
        }
        let formatter = NumberFormatter()
        formatter.locale = posix
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = true
        formatter.groupingSeparator = ","
        formatter.decimalSeparator = "."
        formatter.roundingMode = .halfUp
        formatter.minimumFractionDigits = 2
        formatter.maximumFractionDigits = 2
        return formatter.string(from: NSNumber(value: normalized))
            ?? String(format: "%.2f", locale: posix, normalized)
    }

    public var buyTitle: String { usesNeutralTerms ? "增配" : "买入" }
    public var sellTitle: String { usesNeutralTerms ? "减配" : "卖出" }
    public var holdTitle: String { usesNeutralTerms ? "步进" : "持有" }
    public var observeTitle: String { usesNeutralTerms ? "观测" : "观察" }

    public func primaryAdvanceTitle(hasPosition: Bool) -> String {
        hasPosition ? holdTitle : observeTitle
    }

    public func orderPriceLabel(_ formattedBody: String?) -> String {
        guard let formattedBody, formattedBody != "—" else {
            return usesNeutralTerms ? "参考价 —" : "下单价 —"
        }
        return usesNeutralTerms ? "参考价 \(formattedBody)" : "下单价 ¥ \(formattedBody)"
    }

    // MARK: - 买卖数量框

    public func tradeSheetTitle(isBuy: Bool) -> String {
        isBuy ? buyTitle : sellTitle
    }

    public func portraitCurrentPrice(_ formattedPrice: String?) -> String {
        guard let formattedPrice, formattedPrice != "—" else {
            return usesNeutralTerms ? "当前 —" : "现价 —"
        }
        return usesNeutralTerms ? "当前 \(formattedPrice)" : "现价 ¥\(formattedPrice)"
    }

    public func compactCurrentPrice(_ formattedPrice: String?) -> String {
        guard let formattedPrice, formattedPrice != "—" else {
            return "—"
        }
        return usesNeutralTerms ? formattedPrice : "¥\(formattedPrice)"
    }

    public func availableLimitLabel(isBuy: Bool, groupedShares: String) -> String {
        if usesNeutralTerms {
            return isBuy ? "可增配 \(groupedShares) 份" : "可释放 \(groupedShares) 份"
        }
        return isBuy ? "可买 \(groupedShares) 股" : "可卖 \(groupedShares) 股"
    }

    public func estimateLabel(_ formattedAmount: String?) -> String {
        guard let formattedAmount else {
            return usesNeutralTerms ? "估算 —" : "预估 —"
        }
        return usesNeutralTerms ? "估算 \(formattedAmount)" : "预估 ¥ \(formattedAmount)"
    }

    public func confirmTradeLabel(isBuy: Bool, groupedShares: String) -> String {
        let verb = isBuy ? buyTitle : sellTitle
        let unit = usesNeutralTerms ? "份" : "股"
        return "\(verb) \(groupedShares) \(unit)"
    }

    public var stepMinus100AccessibilityLabel: String { usesNeutralTerms ? "减100份" : "减100股" }
    public var stepPlus100AccessibilityLabel: String { usesNeutralTerms ? "加100份" : "加100股" }

    public func tier5Label(isBuy: Bool) -> String {
        if usesNeutralTerms {
            return isBuy ? "满配" : "归零"
        }
        return isBuy ? "全仓" : "清仓"
    }

    public func positionPresetLabel(
        _ preset: TradePositionPreset,
        isBuy: Bool,
        usesDefaultFractionLabels: Bool
    ) -> String {
        guard let canonical = preset.normalizedForConfig() else {
            return "—"
        }
        switch canonical {
        case .ratio:
            guard let percent = canonical.canonicalRatioPercent else { return "—" }
            if usesDefaultFractionLabels {
                switch percent {
                case 20: return "1/5"
                case 40: return "2/5"
                case 60: return "3/5"
                case 80: return "4/5"
                case 100: return tier5Label(isBuy: isBuy)
                default: break
                }
            }
            return percent == 100 ? tier5Label(isBuy: isBuy) : "\(percent)%"
        case .amount:
            guard let yuan = canonical.canonicalAmountYuan else { return "—" }
            let body = Self.formattedAmountBody(yuan: yuan)
            return usesNeutralTerms ? body : "¥\(body)"
        case .shares(let value):
            let unit = usesNeutralTerms ? "份" : "股"
            return "\(Self.groupedInteger(value))\(unit)"
        }
    }

    public func positionPresetZeroFillHint(isBuy: Bool) -> String {
        if usesNeutralTerms {
            return isBuy ? "可用不足 100 份" : "可释放不足 100 份"
        }
        return isBuy ? "当前不足 1 手（100 股）" : "可卖不足 1 手（100 股）"
    }

    private static func formattedAmountBody(yuan: Int) -> String {
        if yuan >= 10_000 && yuan % 10_000 == 0 {
            return "\(yuan / 10_000)万"
        }
        if yuan >= 10_000 && yuan % 1_000 == 0 {
            let wanTenths = yuan / 1_000
            return "\(wanTenths / 10).\(wanTenths % 10)万"
        }
        return groupedInteger(yuan)
    }

    private static func groupedInteger(_ value: Int) -> String {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = true
        formatter.groupingSeparator = ","
        return formatter.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    // MARK: - 局内交易提示、周期与画线设置

    public static func sanitize(_ raw: String, sensitiveTokens: [String] = []) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for token in sensitiveTokens where !token.isEmpty {
            text = text.replacingOccurrences(of: token, with: "[已脱敏]")
        }
        let patterns = [
            #"[A-Za-z0-9_.\-]+\.sqlite\b"#,
            #"\b\d{4}[-/年]\d{1,2}(?:[-/月]\d{1,2}日?)?\b"#,
            #"\b\d{6,8}\b"#
        ]
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern) {
                let range = NSRange(text.startIndex..<text.endIndex, in: text)
                text = regex.stringByReplacingMatches(in: text, range: range, withTemplate: "[已脱敏]")
            }
        }
        return text.isEmpty ? "未完成训练存档恢复异常，请核实后显式丢弃" : text
    }

    public func sanitizedTradeToast(for error: AppError) -> String {
        guard error.shouldShowToast else { return error.userMessage }
        guard usesNeutralTerms, case .trade(let reason) = error else {
            return error.userMessage
        }
        switch reason {
        case .insufficientCash:    return "可用额度不足"
        case .insufficientHolding: return "可释放份额不足"
        case .invalidShareCount:   return "份数无效"
        case .disabled:            return error.userMessage
        }
    }

    public var periodSheetTitle: String { usesNeutralTerms ? "当前周期设置" : "本局周期设置" }
    public var periodSheetEnabledHeader: String { usesNeutralTerms ? "已启用周期 · 仅当前生效" : "已启用周期 · 仅本局生效" }
    public var currentSessionOnlyBadge: String { usesNeutralTerms ? "仅当前生效" : "仅本局生效" }

    // MARK: - 十字光标悬浮卡

    public var crosshairOpenLabel: String { usesNeutralTerms ? "起" : "开" }
    public var crosshairHighLabel: String { usesNeutralTerms ? "峰" : "高" }
    public var crosshairLowLabel: String { usesNeutralTerms ? "谷" : "低" }
    public var crosshairCloseLabel: String { usesNeutralTerms ? "终" : "收" }
    public var crosshairChangeLabel: String { usesNeutralTerms ? "变动" : "涨跌" }
    public var crosshairChangePctLabel: String { usesNeutralTerms ? "变幅" : "涨跌幅" }
    public var crosshairAvgPriceLabel: String { usesNeutralTerms ? "均值" : "均价" }
    public var crosshairVolumeLabel: String { usesNeutralTerms ? "频次" : "成交量" }
    public var crosshairAmountLabel: String { usesNeutralTerms ? "总额" : "成交额" }

    public func crosshairVolumeValue(_ groupedVolume: String) -> String {
        usesNeutralTerms ? "\(groupedVolume) 份" : "\(groupedVolume) 股"
    }

    public func crosshairAmountYuan(_ groupedYuan: String) -> String {
        usesNeutralTerms ? groupedYuan : "\(groupedYuan) 元"
    }

    // MARK: - 复盘控制栏

    public var reviewStepButtonTitle: String { usesNeutralTerms ? "下一节点" : "下一根" }
    public var reviewJumpToEndButtonTitle: String { "快进到结尾" }

    // MARK: - 设置预览示例

    public var settingsPreviewBadgeSummary: String {
        usesNeutralTerms ? "增配 / 减配 · 累计值 · 偏差率" : "买入 / 卖出 · 总资金 · 收益率"
    }

    // MARK: - 分时图与五日分时（WP-A7）

    public func intradayShortLabel(for mode: IntradayChartMode) -> String {
        switch mode {
        case .off:
            return ""
        case .oneDay:
            return usesNeutralTerms ? "日内" : "分时"
        case .fiveDay:
            return "五日"
        }
    }

    public func intradayFullLabel(for mode: IntradayChartMode) -> String {
        switch mode {
        case .off:
            return intradayKLineOptionTitle
        case .oneDay:
            return usesNeutralTerms ? "当日序列" : "当日分时"
        case .fiveDay:
            return usesNeutralTerms ? "五日序列" : "五日分时"
        }
    }

    public var intradaySectionTitle: String {
        usesNeutralTerms ? "日内视图" : "分时视图"
    }

    public var intradayKLineOptionTitle: String {
        usesNeutralTerms ? "周期序列" : "K线"
    }

    public var intradayPriceLabel: String {
        usesNeutralTerms ? "当前" : "现价"
    }

    public var intradayVwapLabel: String {
        usesNeutralTerms ? "均值" : "均价"
    }

    public var intradayDrawingDisabledToast: String {
        usesNeutralTerms
            ? "日内视图暂不支持标注，请先切换至周期序列"
            : "分时图暂不支持画线，请先切换至K线周期"
    }

    // MARK: - 区间成交量分布（WP-A8 VPVR）

    public var vpvrTitle: String {
        usesNeutralTerms ? "区间频次分布" : "筹码分布 (VPVR)"
    }

    public var vpvrSubtitle: String {
        usesNeutralTerms
            ? "可见范围右侧价位频次分布与峰值基准"
            : "可见范围右侧成交量价位分布与 POC / VA70 基准线"
    }

    public func vpvrBucketLabel(_ count: Int) -> String {
        "分档数：\(count)"
    }
}
