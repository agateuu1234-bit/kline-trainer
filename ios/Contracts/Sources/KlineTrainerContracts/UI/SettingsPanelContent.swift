// ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsPanelContent.swift
// 平台无关纯值 helper：commission 边界换算/格式 + 下载数量校验 + displayMode label。
// 仅 import Foundation（host swift test 全测）；SettingsPanel 壳调用，不重复逻辑。
// Spec: kline_trainer_modules_v1.4.md L2009/L2013（commission 换算）+ plan_v1.5 §6.4（5 控件）
import Foundation

public enum SettingsPanelContent {

    // MARK: - commission 边界换算（spec L2009/L2013：UI 万分之一 ↔ 存储小数率）
    public static func commissionRate(fromUIInputTenThousandth x: Double) -> Double { x * 0.0001 }
    public static func uiDisplayTenThousandth(fromCommissionRate r: Double) -> Double { r * 10000 }

    /// §6.4「精确到小数点后 3 位」：把存储小数率显示成 UI 万分之一字符串。
    public static func formatCommissionUIInput(_ rate: Double) -> String {
        String(format: "%.3f", uiDisplayTenThousandth(fromCommissionRate: rate))
    }

    /// §6.4「不能为空」：解析 UI 万分之一输入 → 存储小数率；空/非数字/负数 → nil。
    /// R-plan-6-1：输入层拒负费率，与 SettingsDAOImpl.saveSettings 守卫形成双层防护。
    public static func parseCommissionUIInput(_ input: String) -> Double? {
        let t = input.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, let ui = Double(t), ui.isFinite, ui >= 0 else { return nil }
        return commissionRate(fromUIInputTenThousandth: ui)
    }

    // MARK: - 下载数量校验（§6.4：整数 1~20）
    public enum DownloadCountValidation: Equatable, Sendable {
        case valid(Int)
        case empty
        case notInteger
        case outOfRange
    }

    public static func validateDownloadCount(_ input: String) -> DownloadCountValidation {
        let t = input.trimmingCharacters(in: .whitespaces)
        if t.isEmpty { return .empty }
        guard let n = Int(t) else { return .notInteger }
        guard (1...20).contains(n) else { return .outOfRange }
        return .valid(n)
    }

    // MARK: - 自定义初始资金（万元，范围 1~10000 万元 → ¥10,000~¥100,000,000）
    public static let minInitialCapitalWan: Double = 1
    public static let maxInitialCapitalWan: Double = 10_000
    public static let initialCapitalEditorTitle = "设置初始资金（万元）"
    public static let initialCapitalPlaceholder = "如 100（1~10000 万元）"
    public static let initialCapitalEditorMessage = "「仅保存」只更新自定义初始资金，仅作下次重置开启新期时的默认本金，不改变当前进行中轮次的初始资金与当前资金；「保存并重置当前资金」会直接开启新一期（0 局空期则原地更新）并清除未完成对局（保留历史存档）。"
    public static let initialCapitalSaveOnlyButton = "仅保存"
    public static let initialCapitalSaveAndResetButton = "保存并重置当前资金"

    public enum InitialCapitalValidation: Equatable, Sendable {
        case valid(Double)
        case empty
        case notNumber
        case outOfRange
    }

    /// 解析并校验「万元」文本输入，合法时按分位四舍五入转换为「元」。
    public static func validateInitialCapitalWan(_ input: String) -> InitialCapitalValidation {
        let t = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return .empty }
        guard !t.contains(where: { $0 == "x" || $0 == "X" || $0 == "e" || $0 == "E" }),
              let wan = Double(t), wan.isFinite else {
            return .notNumber
        }
        guard wan >= minInitialCapitalWan, wan <= maxInitialCapitalWan else {
            return .outOfRange
        }
        let yuan = (wan * 1_000_000).rounded() / 100
        return .valid(yuan)
    }

    public static func initialCapitalErrorMessage(_ validation: InitialCapitalValidation) -> String? {
        switch validation {
        case .valid: return nil
        case .empty: return "请输入初始资金（1~10000 万元）"
        case .notNumber: return "请输入有效数字（1~10000 万元）"
        case .outOfRange: return "初始资金范围需在 1~10000 万元之间"
        }
    }

    private static func makePOSIXNumberFormatter(usesGrouping: Bool, maxFractionDigits: Int) -> NumberFormatter {
        let fmt = NumberFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.numberStyle = .decimal
        fmt.usesGroupingSeparator = usesGrouping
        fmt.groupingSeparator = ","
        fmt.decimalSeparator = "."
        fmt.minimumFractionDigits = 0
        fmt.maximumFractionDigits = maxFractionDigits
        return fmt
    }

    /// 元 → 万元纯数字串（无千分位，供编辑器预填与按钮显示）。
    public static func formatInitialCapitalWan(_ yuan: Double) -> String {
        guard yuan.isFinite, yuan >= 0 else { return "0" }
        let fmt = makePOSIXNumberFormatter(usesGrouping: false, maxFractionDigits: 4)
        return fmt.string(from: NSNumber(value: yuan / 10_000)) ?? "0"
    }

    /// 元 → ¥千分位金额串（最多 2 位小数，省略无意义尾零）。
    public static func formatCapitalYuan(_ yuan: Double) -> String {
        guard yuan.isFinite, yuan >= 0 else { return "¥0" }
        let fmt = makePOSIXNumberFormatter(usesGrouping: true, maxFractionDigits: 2)
        let num = fmt.string(from: NSNumber(value: yuan)) ?? String(format: "%.0f", yuan)
        return "¥\(num)"
    }

    public static func initialCapitalButtonLabel(_ capital: Double) -> String {
        "初始资金：\(formatInitialCapitalWan(capital)) 万元"
    }

    // MARK: - 重置资金文案（RFC-A R-plan-7-2：非破坏性——保留历史记录，仅清未完成对局 + 资金回自定义初始资金）
    public static let resetConfirmTitle = "确认重置资金？"

    public static func resetButtonLabel(forInitialCapital capital: Double) -> String {
        "重置资金（→ \(formatCapitalYuan(capital))，保留记录）"
    }

    public static func resetConfirmMessage(forInitialCapital capital: Double) -> String {
        "有已完成对局时将封存为历史存档并开启新一期；0 局空期将原地更新本期初始资金。资金恢复为 \(formatCapitalYuan(capital))，并清除当前未完成的对局；历史训练记录保留。"
    }

    // MARK: - 佣金试算预览（§4.6(2)）
    public struct CommissionPreview: Equatable, Sendable {
        public let sampleOrderAmount: Double
        public let effectiveRateTenThousandth: Double
        public let estimatedFeeText: String
        public let ruleHintText: String
        public let isMinimumTriggered: Bool

        public init(
            sampleOrderAmount: Double,
            effectiveRateTenThousandth: Double,
            estimatedFeeText: String,
            ruleHintText: String,
            isMinimumTriggered: Bool
        ) {
            self.sampleOrderAmount = sampleOrderAmount
            self.effectiveRateTenThousandth = effectiveRateTenThousandth
            self.estimatedFeeText = estimatedFeeText
            self.ruleHintText = ruleHintText
            self.isMinimumTriggered = isMinimumTriggered
        }
    }

    public static func makeCommissionPreview(
        rateTenThousandthInput: String,
        fallbackRate: Double,
        minCommissionEnabled: Bool,
        sampleOrderAmount: Double = 10_000
    ) -> CommissionPreview {
        let safeAmount = (sampleOrderAmount.isFinite && sampleOrderAmount >= 0) ? sampleOrderAmount : 0
        let safeFallback = (fallbackRate.isFinite && fallbackRate >= 0) ? fallbackRate : 0
        let decimalRate = parseCommissionUIInput(rateTenThousandthInput) ?? safeFallback
        let rateTenThousandth = uiDisplayTenThousandth(fromCommissionRate: decimalRate)
        let rawFee = safeAmount * rateTenThousandth * 0.0001
        let effectiveFee = minCommissionEnabled ? max(5.0, rawFee) : rawFee
        let isMinimumTriggered = minCommissionEnabled && rawFee < 5.0
        let estimatedFeeText = String(format: "¥%.2f", locale: Locale(identifier: "en_US_POSIX"), effectiveFee)
        let ruleHintText: String
        if !minCommissionEnabled {
            ruleHintText = "（免 5 生效，按实际比例收取）"
        } else if isMinimumTriggered {
            ruleHintText = "（已触发最低 5 元限制）"
        } else {
            ruleHintText = "（已超过 5 元起收线）"
        }
        return CommissionPreview(
            sampleOrderAmount: safeAmount,
            effectiveRateTenThousandth: rateTenThousandth,
            estimatedFeeText: estimatedFeeText,
            ruleHintText: ruleHintText,
            isMinimumTriggered: isMinimumTriggered
        )
    }

    // MARK: - 显示模式 label（§6.4：白天/夜间/跟随系统）
    public static func displayModeLabel(_ mode: DisplayMode) -> String {
        switch mode {
        case .light: return "白天模式"
        case .dark: return "夜间模式"
        case .system: return "跟随系统"
        }
    }
    public static let displayModeOrder: [DisplayMode] = [.light, .dark, .system]

    // MARK: - 仓位快捷档（WP-A9：摘要文案与输入粒度校验）

    public enum PositionPresetInputValidation: Equatable, Sendable {
        case valid(TradePositionPreset)
        case empty
        case invalidFormat
        case outOfRange
        case nonLotShares
    }

    public static let duplicatePositionPresetsErrorMessage = "存在重复快捷档，请修改后再保存"

    public static func positionPresetsSummary(for config: TradePositionPresetsConfig) -> String {
        let normalized = config.normalized()
        return normalized.isDefault ? "默认 5 档" : "自定义 \(normalized.presets.count) 档"
    }

    public static func validatePositionPresetInput(
        _ input: String,
        kind: TradePositionPresetKind
    ) -> PositionPresetInputValidation {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return .empty }
        guard isStrictDecimalIntegerSyntax(trimmed) else { return .invalidFormat }
        guard let value = Int(trimmed) else { return .outOfRange }

        switch kind {
        case .ratio:
            guard (1...100).contains(value) else { return .outOfRange }
            return .valid(.ratio(Double(value) / 100.0))
        case .amount:
            let minAmount = Int(TradePositionPreset.minAmount)
            let maxAmount = Int(TradePositionPreset.maxAmount)
            guard (minAmount...maxAmount).contains(value) else { return .outOfRange }
            return .valid(.amount(Double(value)))
        case .shares:
            guard (TradePositionPreset.minShares...TradePositionPreset.maxShares).contains(value) else {
                return .outOfRange
            }
            guard value % TradePositionPreset.shareLotSize == 0 else { return .nonLotShares }
            return .valid(.shares(value))
        }
    }

    public static func positionPresetInputErrorMessage(
        _ validation: PositionPresetInputValidation,
        kind: TradePositionPresetKind
    ) -> String? {
        switch validation {
        case .valid:
            return nil
        case .empty:
            switch kind {
            case .ratio: return "请输入比例（1~100%）"
            case .amount: return "请输入金额（100~100,000,000 元）"
            case .shares: return "请输入股数（100~10,000,000 股）"
            }
        case .invalidFormat:
            switch kind {
            case .ratio: return "比例仅支持 1~100 的整数"
            case .amount: return "金额仅支持 100~100,000,000 的整数元"
            case .shares: return "股数仅支持 100 的整数倍"
            }
        case .outOfRange:
            switch kind {
            case .ratio: return "比例范围需在 1~100% 之间"
            case .amount: return "金额范围需在 100~100,000,000 元之间"
            case .shares: return "股数范围需在 100~10,000,000 股之间"
            }
        case .nonLotShares:
            return "股数须为 100 的整数倍"
        }
    }

    public static func formatPositionPresetInput(_ preset: TradePositionPreset) -> String {
        switch preset {
        case .ratio(let value):
            guard value.isFinite else { return "20" }
            let percent = max(1, min(100, Int((value * 100).rounded(.toNearestOrAwayFromZero))))
            return "\(percent)"
        case .amount(let value):
            guard value.isFinite else { return "100" }
            let yuan = max(Int(TradePositionPreset.minAmount), Int(value.rounded(.toNearestOrAwayFromZero)))
            return "\(yuan)"
        case .shares(let value):
            return "\(value)"
        }
    }

    public static func validatePositionPresetsDraft(_ presets: [TradePositionPreset]) -> String? {
        let countRange = TradePositionPresetsConfig.minCount...TradePositionPresetsConfig.maxCount
        guard countRange.contains(presets.count) else {
            return "快捷档数量需在 \(TradePositionPresetsConfig.minCount)~\(TradePositionPresetsConfig.maxCount) 档之间"
        }
        guard presets.allSatisfy(\.isValid) else {
            return "存在无效快捷档，请检查输入范围与粒度"
        }
        let normalized = TradePositionPresetsConfig(presets: presets).normalized()
        if normalized.presets.count < presets.count {
            return duplicatePositionPresetsErrorMessage
        }
        return nil
    }

    private static func isStrictDecimalIntegerSyntax(_ trimmed: String) -> Bool {
        var body = trimmed[...]
        if body.first == "-" {
            body = body.dropFirst()
        }
        return !body.isEmpty && body.allSatisfy { $0.isASCII && $0.isNumber }
    }
}
