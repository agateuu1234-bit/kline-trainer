// ios/Contracts/Sources/KlineTrainerContracts/UI/TradeBoxContent.swift
// RFC-A A2：买卖框纯值。给定 action/price/cash/holding/fees/qty → 可买可卖/预估/各档填入/确认使能。
// 仅 import Foundation —— host 全测。

import Foundation

/// 交易方向（买 / 卖）。
public enum TradeAction: Equatable, Sendable {
    case buy
    case sell
}

public struct TradeBoxContent: Equatable, Sendable {
    public let action: TradeAction
    public let price: Double
    public let cash: Double
    public let holding: Int
    public let fees: FeeSnapshot
    public let qty: Int
    public let chartSkin: AppChartSkin
    public let copySanitizationMode: CopySanitizationMode
    public let positionPresets: TradePositionPresetsConfig

    public struct PresetFillItem: Equatable, Sendable, Identifiable {
        public let preset: TradePositionPreset
        public let label: String
        public let shares: Int

        public var id: TradePositionPreset { preset }

        public init(preset: TradePositionPreset, label: String, shares: Int) {
            self.preset = preset
            self.label = label
            self.shares = shares
        }
    }

    public init(action: TradeAction, price: Double, cash: Double, holding: Int,
                fees: FeeSnapshot, qty: Int,
                chartSkin: AppChartSkin = .default,
                copySanitizationMode: CopySanitizationMode = .default,
                positionPresets: TradePositionPresetsConfig = .default) {
        self.action = action; self.price = price; self.cash = cash
        self.holding = holding; self.fees = fees; self.qty = qty
        self.chartSkin = chartSkin; self.copySanitizationMode = copySanitizationMode
        self.positionPresets = positionPresets.normalized()
    }

    private var sanitizer: DisplayTextSanitizer {
        DisplayTextSanitizer(skin: chartSkin, mode: copySanitizationMode)
    }

    /// 当前下单价有限且持仓估值未溢出（fail-closed：防止极端或非有限报价触发误填入/确认）。
    public var hasFiniteTradeValuation: Bool {
        guard price.isFinite, price > 0, cash.isFinite, holding >= 0 else { return false }
        if case .finite = LedgerKernel.valuation(cash: cash, shares: holding, markPrice: price) {
            return true
        }
        return false
    }

    /// 有界格式化当前下单价（极端正有限价走紧凑科学记数；负值/非有限返 nil）。
    public var formattedPrice: String? {
        DisplayTextSanitizer.formatQuotedPriceBody(price)
    }

    /// 可买（买=fee-aware 上限）/ 可卖（卖=全部持仓）。
    public var limitShares: Int {
        switch action {
        case .buy:  return TradeCalculator.maxBuyableShares(cash: cash, price: price, fees: fees)
        case .sell: return holding
        }
    }

    public var limitLabel: String {
        let n = Self.grouped(limitShares)
        return sanitizer.availableLimitLabel(isBuy: action == .buy, groupedShares: n)
    }

    /// 唯一有效下单股数（codex R-plan-1）：预估/确认文案/使能/提交全用它，杜绝「显示≠提交」。
    /// D7 卖清仓例外：qty==holding(>0) → 原值（含奇数）；否则 lot-floor 后 clamp [0, limitShares]。
    public var effectiveShares: Int {
        if action == .sell && qty == holding && holding > 0 { return holding }
        let lot = (qty / TradeCalculator.shareLotSize) * TradeCalculator.shareLotSize
        return min(max(0, lot), limitShares)
    }

    /// 预估：买=totalCost / 卖=proceeds；用 effectiveShares 经 quote 校验，非法 → "—"。
    public var estimateLabel: String {
        guard hasFiniteTradeValuation else { return sanitizer.estimateLabel(nil) }
        let s = effectiveShares
        switch action {
        case .buy:
            if case .success(let q) = TradeCalculator.quoteBuy(cash: cash, shares: s, price: price, fees: fees) {
                return sanitizer.estimateLabel(Self.currency(q.totalCost))
            }
        case .sell:
            if case .success(let q) = TradeCalculator.quoteSell(cash: cash, holding: holding, shares: s, price: price, fees: fees) {
                return sanitizer.estimateLabel(Self.currency(q.proceeds))
            }
        }
        return sanitizer.estimateLabel(nil)
    }

    /// 确认使能 = 估值有效且 effectiveShares 经 quote 精确校验成功（非仅 ≤limit；非整手/0 → 禁用）。
    public var confirmEnabled: Bool {
        guard hasFiniteTradeValuation else { return false }
        let s = effectiveShares
        guard s > 0 else { return false }
        switch action {
        case .buy:
            if case .success = TradeCalculator.quoteBuy(cash: cash, shares: s, price: price, fees: fees) { return true }
        case .sell:
            if case .success = TradeCalculator.quoteSell(cash: cash, holding: holding, shares: s, price: price, fees: fees) { return true }
        }
        return false
    }

    /// 确认文案 = effectiveShares（与提交一致）。
    public var confirmLabel: String {
        sanitizer.confirmTradeLabel(isBuy: action == .buy, groupedShares: Self.grouped(effectiveShares))
    }

    /// 比例快捷填入股数（点击后填入数量框）。
    public func fillShares(_ tier: PositionTier) -> Int {
        guard hasFiniteTradeValuation else { return 0 }
        switch action {
        case .buy:  return TradeCalculator.sharesForBuyTier(cash: cash, price: price, tier: tier, fees: fees)
        case .sell: return TradeCalculator.sharesForSellTier(holding: holding, tier: tier)
        }
    }

    /// 快捷档位填入股数：默认 5 档严格沿用既有 `sharesForBuyTier` / `sharesForSellTier`，自定义档位走精确零容差计算。
    public func fillShares(_ preset: TradePositionPreset) -> Int {
        guard hasFiniteTradeValuation else { return 0 }
        if positionPresets.isDefault, let tier = Self.defaultTier(for: preset) {
            return fillShares(tier)
        }
        switch action {
        case .buy:
            return TradeCalculator.sharesForBuyPreset(cash: cash, price: price, preset: preset, fees: fees)
        case .sell:
            return TradeCalculator.sharesForSellPreset(holding: holding, price: price, preset: preset)
        }
    }

    /// 5 档标签：1/5..4/5 + 末档（买=全仓 / 卖=清仓）。
    public var tierLabels: [String] {
        PositionTier.allCases.map { tier in
            tier == .tier5 ? sanitizer.tier5Label(isBuy: action == .buy) : tier.rawValue
        }
    }

    /// 当前配置的快捷填入档位列表：默认配置保留原 5 档路径与标签，自定义配置按保存值与脱敏规则生成。
    public var presetItems: [PresetFillItem] {
        if positionPresets.isDefault {
            return zip(PositionTier.allCases, TradePositionPresetsConfig.default.presets).map { tier, preset in
                let label = tier == .tier5 ? sanitizer.tier5Label(isBuy: action == .buy) : tier.rawValue
                return PresetFillItem(preset: preset, label: label, shares: fillShares(tier))
            }
        }
        return positionPresets.presets.map { preset in
            PresetFillItem(
                preset: preset,
                label: sanitizer.positionPresetLabel(
                    preset,
                    isBuy: action == .buy,
                    usesDefaultFractionLabels: false
                ),
                shares: fillShares(preset)
            )
        }
    }

    /// 快捷档计算结果为 0 股时返回内联提示，否则返回 nil。
    public func zeroFillHint(for item: PresetFillItem) -> String? {
        guard item.shares == 0 else { return nil }
        return sanitizer.positionPresetZeroFillHint(isBuy: action == .buy)
    }

    private static func defaultTier(for preset: TradePositionPreset) -> PositionTier? {
        switch preset {
        case .ratio(0.2): return .tier1
        case .ratio(0.4): return .tier2
        case .ratio(0.6): return .tier3
        case .ratio(0.8): return .tier4
        case .ratio(1.0): return .tier5
        default: return nil
        }
    }

    /// R-plan-21-1：买卖框 SwiftUI 视图身份键——绑 (panel, action, tick)，请求任一变即新身份 → @State qty 重置。
    public static func boxIdentity(panel: PanelId, action: TradeAction, tick: Int) -> String {
        "\(panel)-\(action)-\(tick)"
    }

    private static func grouped(_ v: Int) -> String {
        let f = NumberFormatter(); f.locale = Locale(identifier: "en_US_POSIX")
        f.numberStyle = .decimal; f.usesGroupingSeparator = true; f.groupingSeparator = ","
        return f.string(from: NSNumber(value: v)) ?? "\(v)"
    }
    private static func currency(_ v: Double) -> String {
        let f = NumberFormatter(); f.locale = Locale(identifier: "en_US_POSIX")
        f.numberStyle = .decimal; f.usesGroupingSeparator = true; f.groupingSeparator = ","
        f.minimumFractionDigits = 0; f.maximumFractionDigits = 0   // 预估取整元，避免小数噪声
        return f.string(from: NSNumber(value: v.rounded())) ?? "\(Int(v.rounded()))"
    }
}
