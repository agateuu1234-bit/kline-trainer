// ios/Contracts/Sources/KlineTrainerContracts/UI/TradeActionBar.swift
// RFC-B T2 底部交易薄条：Period.shortLabel + TradeActionBarContent 纯值 + TradeActionBar 视图。

import CoreGraphics
import Foundation

extension Period {
    /// T2 分段钮短标签（RFC-B D10）。
    public var shortLabel: String {
        switch self {
        case .m1:      return "1分"
        case .m3:      return "3分"
        case .m5:      return "5分"
        case .m15:     return "15分"
        case .m30:     return "30分"
        case .m60:     return "60分"
        case .daily:   return "日线"
        case .weekly:  return "周线"
        case .monthly: return "月线"
        }
    }
}

/// 平台无关纯值：T2 薄条显示串。价 = 全局 currentPrice（中性措辞，非 per-period，RFC-B §5）。host 测。
public struct TradeActionBarContent: Equatable, Sendable {
    public let priceLabel: String

    public init(price: Double,
                chartSkin: AppChartSkin = .default,
                copySanitizationMode: CopySanitizationMode = .default) {
        let f = NumberFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.numberStyle = .decimal
        f.usesGroupingSeparator = true
        f.groupingSeparator = ","
        f.minimumFractionDigits = 2
        f.maximumFractionDigits = 2
        let body = f.string(from: NSNumber(value: price)) ?? String(format: "%.2f", price)
        let sanitizer = DisplayTextSanitizer(skin: chartSkin, mode: copySanitizationMode)
        self.priceLabel = sanitizer.orderPriceLabel(body)
    }
}

/// 防过期下单守卫（codex R2/R3-high）：买卖档位条捕获「开条时的 (下单周期, globalTick)」；选档执行前
/// 比对该 panel 当前周期 + 当前 tick。任一不符 = 状态已变（周期被分段钮/两指滑切；或 tick 被持有/观察/
/// 买卖推进）→ 该条作废，**不得按新状态下单**（否则对错周期/错 tick 价成交 + autosave 不可逆）。
/// 平台无关纯函数，host 测。
public func tradeStripStillValid(capturedPeriod: Period, currentPeriod: Period,
                                 capturedTick: Int, currentTick: Int) -> Bool {
    capturedPeriod == currentPeriod && capturedTick == currentTick
}

/// 竖屏窄手机底部交易栏纯数值布局约束（host 可测 + UI 消费，保证 3 个中文动作标签完整显示不省略）。
public enum TradeActionBarPortraitLayout {
    public struct TierMetrics: Equatable, Sendable {
        public let horizontalPadding: CGFloat
        public let itemSpacing: CGFloat
        public let dualPeriodWidth: CGFloat
        public let maxPriceWidth: CGFloat
        public let buttonMinWidth: CGFloat
        public let buttonHorizontalPadding: CGFloat
        public let priceFontSize: CGFloat
        public let priceLineLimit: Int
    }

    public static let standard = TierMetrics(
        horizontalPadding: 12,
        itemSpacing: 6,
        dualPeriodWidth: 94,
        maxPriceWidth: 88,
        buttonMinWidth: 46,
        buttonHorizontalPadding: 6,
        priceFontSize: 10.5,
        priceLineLimit: 1
    )

    public static let compact = TierMetrics(
        horizontalPadding: 10,
        itemSpacing: 4,
        dualPeriodWidth: 86,
        maxPriceWidth: 52,
        buttonMinWidth: 42,
        buttonHorizontalPadding: 5,
        priceFontSize: 9.5,
        priceLineLimit: 2
    )

    public static let standardHorizontalPadding: CGFloat = standard.horizontalPadding
    public static let standardItemSpacing: CGFloat = standard.itemSpacing
    public static let standardDualPeriodWidth: CGFloat = standard.dualPeriodWidth
    public static let standardMaxPriceWidth: CGFloat = standard.maxPriceWidth
    public static let standardButtonMinWidth: CGFloat = standard.buttonMinWidth
    public static let standardButtonHorizontalPadding: CGFloat = standard.buttonHorizontalPadding

    public static let compactHorizontalPadding: CGFloat = compact.horizontalPadding
    public static let compactItemSpacing: CGFloat = compact.itemSpacing
    public static let compactDualPeriodWidth: CGFloat = compact.dualPeriodWidth
    public static let compactMaxPriceWidth: CGFloat = compact.maxPriceWidth
    public static let compactButtonMinWidth: CGFloat = compact.buttonMinWidth
    public static let compactButtonHorizontalPadding: CGFloat = compact.buttonHorizontalPadding

    public static let actionLabelFontSize: CGFloat = 14
    public static let actionButtonHeight: CGFloat = 31

    public static func availableActionButtonWidth(
        containerWidth: CGFloat,
        periodWidth: CGFloat,
        priceWidth: CGFloat,
        usesCompactTier: Bool,
        actionCount: Int = 3
    ) -> CGFloat {
        guard actionCount > 0 else { return 0 }
        let tier = usesCompactTier ? compact : standard
        let totalSpacing = tier.itemSpacing * CGFloat(actionCount + 1)
        let remaining = containerWidth - (tier.horizontalPadding * 2) - totalSpacing - periodWidth - priceWidth
        return max(0, remaining / CGFloat(actionCount))
    }

    public static func minRequiredButtonWidth(
        labelTextWidth: CGFloat,
        horizontalPadding: CGFloat
    ) -> CGFloat {
        max(0, labelTextWidth) + max(0, horizontalPadding) * 2
    }

    public static func fitsStandardTier(
        containerWidth: CGFloat,
        periodWidth: CGFloat = standardDualPeriodWidth,
        priceWidth: CGFloat = standardMaxPriceWidth
    ) -> Bool {
        availableActionButtonWidth(
            containerWidth: containerWidth,
            periodWidth: periodWidth,
            priceWidth: priceWidth,
            usesCompactTier: false
        ) >= standardButtonMinWidth
    }
}

#if canImport(UIKit)
import SwiftUI

/// RFC-B T2：底部固定薄条。周期分段钮(active 切换) + 中性下单价 + 买/卖/持有。
struct TradeActionBar: View {
    let content: TradeActionBarContent
    let upperPeriod: Period
    let lowerPeriod: Period
    @Binding var activePanel: PanelId
    var paneMode: PaneDisplayMode = .dual
    var visiblePanelPeriods: [(panel: PanelId, period: Period)] = []
    var panelIntradayModes: [PanelId: IntradayChartMode] = [:]
    var chartSkin: AppChartSkin = .default
    var copySanitizationMode: CopySanitizationMode = .default
    let buyEnabled: Bool
    let sellEnabled: Bool
    let holdLabel: String           // "持有" / "观察"
    var isCompactLandscape: Bool = false
    var isSpaciousWidth: Bool = false
    var padActionButtonWidth: CGFloat = 112
    var landscapeHandedness: LandscapeHandedness = .rightHanded
    var onToggleLandscapeHandedness: (() -> Void)? = nil
    var horizontalSafeLeading: CGFloat = 0
    var horizontalSafeTrailing: CGFloat = 0
    var bottomSafeInset: CGFloat = 0
    let onBuy: () -> Void
    let onSell: () -> Void
    let onHold: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    private var sanitizer: DisplayTextSanitizer {
        DisplayTextSanitizer(skin: chartSkin, mode: copySanitizationMode)
    }

    private var palette: AppPalette {
        let baseScheme: AppColorScheme = colorScheme == .dark ? .dark : .light
        return AppPalette.palette(for: chartSkin.effectiveColorScheme(for: baseScheme), skin: chartSkin)
    }

    private var buyTint: Color {
        chartSkin == .normal ? .red : palette.skinTokens.chrome.buyButtonTint.swiftUIColor
    }

    private var sellTint: Color {
        chartSkin == .normal ? .green : palette.skinTokens.chrome.sellButtonTint.swiftUIColor
    }

    private var panelAccent: Color {
        chartSkin == .normal ? .red : palette.skinTokens.chrome.activePanelAccent.swiftUIColor
    }

    var body: some View {
        if isCompactLandscape {
            landscapeBody
        } else if isSpaciousWidth {
            padBody
        } else {
            portraitBody
        }
    }

    private var portraitBody: some View {
        // 单行：自适应窄手机宽度的周期钮 + 下单价 + 买/卖/持有 紧凑胶囊按钮。
        // 外层仍钉死 BottomBarMetrics.height(isCompactLandscape: false)，保持图区高度不变、切换零跳动。
        ViewThatFits(in: .horizontal) {
            portraitRow(tier: TradeActionBarPortraitLayout.standard)
            portraitRow(tier: TradeActionBarPortraitLayout.compact)
        }
        .padding(.vertical, 6)
        .frame(maxWidth: isSpaciousWidth ? 720 : .infinity)
        .frame(maxWidth: .infinity)
        // 与 DrawingBottomBar/ReviewControlBar 共享同一固定高度（1a-iii 切片1 Task1 fix）→ 切换零跳动。
        .frame(height: BottomBarMetrics.height(isCompactLandscape: false))
        // 仅**背景**下探到屏幕底与横屏两侧安全区（内容留在安全区内）
        .background(.bar, ignoresSafeAreaEdges: [.bottom, .horizontal])
    }

    private func portraitRow(tier: TradeActionBarPortraitLayout.TierMetrics) -> some View {
        HStack(spacing: tier.itemSpacing) {
            periodSelectorView(segmentedWidth: tier.dualPeriodWidth)
            Text(content.priceLabel)
                .font(.system(size: tier.priceFontSize))
                .foregroundStyle(.secondary)
                .lineLimit(tier.priceLineLimit)
                .minimumScaleFactor(0.75)
                .allowsTightening(true)
                .frame(maxWidth: tier.maxPriceWidth, alignment: .leading)
                .layoutPriority(1)
            portraitActionButton(title: sanitizer.buyTitle, tint: buyTint, enabled: buyEnabled, tier: tier, action: onBuy)
            portraitActionButton(title: sanitizer.sellTitle, tint: sellTint, enabled: sellEnabled, tier: tier, action: onSell)
            portraitActionButton(title: holdLabel, tint: .accentColor, enabled: true, tier: tier, action: onHold)
        }
        .padding(.horizontal, tier.horizontalPadding)
    }

    private func portraitActionButton(
        title: String,
        tint: Color,
        enabled: Bool,
        tier: TradeActionBarPortraitLayout.TierMetrics,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: TradeActionBarPortraitLayout.actionLabelFontSize, weight: .semibold))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(
            PortraitTradeActionButtonStyle(
                tint: tint,
                colorScheme: colorScheme,
                horizontalPadding: tier.buttonHorizontalPadding
            )
        )
        .frame(minWidth: tier.buttonMinWidth, maxWidth: .infinity)
        .disabled(!enabled)
        .accessibilityLabel(title)
    }

    private var landscapeBody: some View {
        LandscapeSymmetricBottomBar(
            priceLabel: content.priceLabel,
            handedness: landscapeHandedness,
            horizontalSafeLeading: horizontalSafeLeading,
            horizontalSafeTrailing: horizontalSafeTrailing,
            bottomSafeInset: bottomSafeInset,
            selectorAndToggle: { selectorCluster },
            actionButtons: { tradeActionGroup }
        )
    }

    private var padBody: some View {
        PadSymmetricBottomBar(
            priceLabel: content.priceLabel,
            handedness: landscapeHandedness,
            horizontalSafeLeading: horizontalSafeLeading,
            horizontalSafeTrailing: horizontalSafeTrailing,
            selectorAndToggle: { selectorCluster },
            actionButtons: { padTradeActionGroup }
        )
    }

    private var selectorCluster: some View {
        HStack(spacing: 6) {
            if landscapeHandedness == .rightHanded {
                periodSelectorView
                handednessToggleView
            } else {
                handednessToggleView
                periodSelectorView
            }
        }
    }

    @ViewBuilder
    private var handednessToggleView: some View {
        if let onToggleLandscapeHandedness {
            LandscapeHandednessToggleButton(
                handedness: landscapeHandedness,
                onToggle: onToggleLandscapeHandedness
            )
        }
    }

    private var tradeActionGroup: some View {
        HStack(spacing: 6) {
            Button(sanitizer.buyTitle, action: onBuy)
                .disabled(!buyEnabled)
                .tint(buyTint)
                .frame(width: 64)
                .accessibilityLabel(sanitizer.buyTitle)
            Button(sanitizer.sellTitle, action: onSell)
                .disabled(!sellEnabled)
                .tint(sellTint)
                .frame(width: 64)
                .accessibilityLabel(sanitizer.sellTitle)
            Button(holdLabel, action: onHold)
                .frame(width: 64)
                .accessibilityLabel(holdLabel)
        }
    }

    private var padTradeActionGroup: some View {
        HStack(spacing: 8) {
            Button(action: onBuy) {
                Text(sanitizer.buyTitle)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity)
            }
            .disabled(!buyEnabled)
            .tint(buyTint)
            .frame(width: padActionButtonWidth)
            .accessibilityLabel(sanitizer.buyTitle)
            Button(action: onSell) {
                Text(sanitizer.sellTitle)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity)
            }
            .disabled(!sellEnabled)
            .tint(sellTint)
            .frame(width: padActionButtonWidth)
            .accessibilityLabel(sanitizer.sellTitle)
            Button(action: onHold) {
                Text(holdLabel)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity)
            }
            .frame(width: padActionButtonWidth)
            .accessibilityLabel(holdLabel)
        }
    }

    private var effectivePanelPeriods: [(panel: PanelId, period: Period)] {
        if !visiblePanelPeriods.isEmpty {
            return visiblePanelPeriods
        }
        return paneMode.visiblePanels.map { panel in
            (panel, panel == .upper ? upperPeriod : lowerPeriod)
        }
    }

    private func panelDisplayLabel(for panel: PanelId, fallbackPeriod: Period) -> String {
        let mode = panelIntradayModes[panel] ?? .off
        if mode.isActive {
            return sanitizer.intradayShortLabel(for: mode)
        }
        return fallbackPeriod.shortLabel
    }

    private var activePeriodLabel: String {
        if let match = effectivePanelPeriods.first(where: { $0.panel == activePanel }) {
            return panelDisplayLabel(for: match.panel, fallbackPeriod: match.period)
        }
        let fallbackPeriod = (activePanel == .upper ? upperPeriod : lowerPeriod)
        return panelDisplayLabel(for: activePanel, fallbackPeriod: fallbackPeriod)
    }

    static func resolvedSinglePeriodLabel(
        visiblePanel: PanelId,
        upperPeriod: Period,
        lowerPeriod: Period,
        visiblePanelPeriods: [(panel: PanelId, period: Period)],
        panelIntradayModes: [PanelId: IntradayChartMode] = [:],
        sanitizer: DisplayTextSanitizer = DisplayTextSanitizer(skin: .default, mode: .default)
    ) -> String {
        let mode = panelIntradayModes[visiblePanel] ?? .off
        if mode.isActive {
            return sanitizer.intradayShortLabel(for: mode)
        }
        let period = visiblePanelPeriods.first(where: { $0.panel == visiblePanel })?.period
            ?? (visiblePanel == .upper ? upperPeriod : lowerPeriod)
        return period.shortLabel
    }

    private var periodSelectorView: some View {
        periodSelectorView(segmentedWidth: 104)
    }

    @ViewBuilder
    private func periodSelectorView(segmentedWidth: CGFloat) -> some View {
        switch paneMode {
        case .dual:
            Picker("下单周期", selection: $activePanel) {
                Text(panelDisplayLabel(for: .upper, fallbackPeriod: upperPeriod)).tag(PanelId.upper)
                Text(panelDisplayLabel(for: .lower, fallbackPeriod: lowerPeriod)).tag(PanelId.lower)
            }
            .pickerStyle(.segmented)
            .frame(width: segmentedWidth)
            .accessibilityLabel("下单周期")
        case .single(let visiblePanel):
            let label = Self.resolvedSinglePeriodLabel(
                visiblePanel: visiblePanel,
                upperPeriod: upperPeriod,
                lowerPeriod: lowerPeriod,
                visiblePanelPeriods: effectivePanelPeriods,
                panelIntradayModes: panelIntradayModes,
                sanitizer: sanitizer
            )
            singlePeriodPill(label: label)
        case .multiGrid(let template):
            multiGridPeriodSelectorView(template: template, segmentedWidth: segmentedWidth)
        }
    }

    @ViewBuilder
    private func multiGridPeriodSelectorView(template: MultiGridTemplate, segmentedWidth: CGFloat) -> some View {
        let items = effectivePanelPeriods
        if template.cellCount == 1 {
            let first = items.first
            let label = first.map { panelDisplayLabel(for: $0.panel, fallbackPeriod: $0.period) }
                ?? panelDisplayLabel(for: .upper, fallbackPeriod: upperPeriod)
            singlePeriodPill(label: label)
        } else if items.count == 2 {
            Picker("下单周期", selection: $activePanel) {
                ForEach(items, id: \.panel) { item in
                    Text(panelDisplayLabel(for: item.panel, fallbackPeriod: item.period)).tag(item.panel)
                }
            }
            .pickerStyle(.segmented)
            .frame(width: segmentedWidth)
            .accessibilityLabel("下单周期")
        } else {
            Menu {
                ForEach(items, id: \.panel) { item in
                    Button {
                        selectActivePanelAction(item.panel)
                    } label: {
                        let labelText = panelDisplayLabel(for: item.panel, fallbackPeriod: item.period)
                        if item.panel == activePanel {
                            Label(labelText, systemImage: "checkmark")
                        } else {
                            Text(labelText)
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(activePeriodLabel)
                        .font(.system(size: 13, weight: .semibold))
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                }
                .foregroundStyle(panelAccent)
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(panelAccent.opacity(0.12), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(panelAccent.opacity(0.45), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("下单周期 \(activePeriodLabel)")
        }
    }

    func selectActivePanelAction(_ panel: PanelId) {
        activePanel = panel
    }

    private func singlePeriodPill(label: String) -> some View {
        Text(label)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(panelAccent)
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(panelAccent.opacity(0.12), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(panelAccent.opacity(0.45), lineWidth: 1))
            .accessibilityLabel("下单周期 \(label)")
    }
}

/// 横屏左右对称底栏容器：动作按钮组按左手/右手偏好靠左或靠右，周期与左右手开关对向镜像，单价居底正中。
struct LandscapeSymmetricBottomBar<SelectorContent: View, ActionContent: View>: View {
    let priceLabel: String
    let handedness: LandscapeHandedness
    let horizontalSafeLeading: CGFloat
    let horizontalSafeTrailing: CGFloat
    var bottomSafeInset: CGFloat = 0
    @ViewBuilder let selectorAndToggle: () -> SelectorContent
    @ViewBuilder let actionButtons: () -> ActionContent

    private var priceView: some View {
        Text(priceLabel)
            .font(.system(size: 11.5, weight: .medium).monospacedDigit())
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .allowsHitTesting(false)
    }

    var body: some View {
        HStack(spacing: 8) {
            if handedness == .rightHanded {
                selectorAndToggle()
                Spacer(minLength: 8)
                HStack(spacing: 8) {
                    priceView
                    actionButtons()
                }
            } else {
                HStack(spacing: 8) {
                    actionButtons()
                    priceView
                }
                Spacer(minLength: 8)
                selectorAndToggle()
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.regular)
        .font(.system(size: 14).weight(.semibold))
        .padding(.leading, max(12, horizontalSafeLeading))
        .padding(.trailing, max(12, horizontalSafeTrailing))
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity)
        .frame(height: BottomBarMetrics.height(isCompactLandscape: true))
        .padding(.bottom, max(0, bottomSafeInset))
        .background(.bar, ignoresSafeAreaEdges: [.bottom, .horizontal])
    }
}

struct LandscapeHandednessToggleButton: View {
    let handedness: LandscapeHandedness
    let onToggle: () -> Void

    var body: some View {
        Button(action: onToggle) {
            HStack(spacing: 3) {
                Image(systemName: "arrow.left.arrow.right")
                    .font(.system(size: 10.5, weight: .semibold))
                Text(handedness.toggleButtonTitle)
                    .font(.system(size: 11.5, weight: .medium))
                    .lineLimit(1)
            }
        }
        .controlSize(.small)
        .accessibilityLabel(handedness.toggleAccessibilityLabel)
        .accessibilityIdentifier("landscapeHandednessToggleButton")
    }
}

/// iPad 底栏对称容器（竖屏 & 横屏统一）：动作键聚拢分组、周期+左右手+下单价贴对侧，按左右手偏好镜像。
struct PadSymmetricBottomBar<SelectorContent: View, ActionContent: View>: View {
    let priceLabel: String
    let handedness: LandscapeHandedness
    let horizontalSafeLeading: CGFloat
    let horizontalSafeTrailing: CGFloat
    @ViewBuilder let selectorAndToggle: () -> SelectorContent
    @ViewBuilder let actionButtons: () -> ActionContent

    private var priceView: some View {
        Text(priceLabel)
            .font(.system(size: 12.5, weight: .medium).monospacedDigit())
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .allowsHitTesting(false)
    }

    var body: some View {
        HStack(spacing: 10) {
            if handedness == .rightHanded {
                selectorAndToggle()
                priceView
                Spacer(minLength: 12)
                actionButtons()
            } else {
                actionButtons()
                Spacer(minLength: 12)
                priceView
                selectorAndToggle()
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.regular)
        .font(.system(size: 14.5, weight: .semibold))
        .padding(.leading, max(16, horizontalSafeLeading))
        .padding(.trailing, max(16, horizontalSafeTrailing))
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity)
        .frame(height: BottomBarMetrics.height(isCompactLandscape: false))
        .background(.bar, ignoresSafeAreaEdges: [.bottom, .horizontal])
    }
}

private struct PortraitTradeActionButtonStyle: ButtonStyle {
    let tint: Color
    let colorScheme: ColorScheme
    let horizontalPadding: CGFloat
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let fg: Color = isEnabled ? tint : .secondary.opacity(0.65)
        let bgOpacity: Double = isEnabled
            ? (colorScheme == .dark ? 0.22 : 0.14)
            : (colorScheme == .dark ? 0.16 : 0.10)
        let bgColor: Color = (isEnabled ? tint : .secondary).opacity(bgOpacity)
        return configuration.label
            .foregroundStyle(fg)
            .padding(.horizontal, horizontalPadding)
            .frame(
                maxWidth: .infinity,
                minHeight: TradeActionBarPortraitLayout.actionButtonHeight,
                maxHeight: TradeActionBarPortraitLayout.actionButtonHeight
            )
            .background(bgColor, in: Capsule())
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.72 : 1.0)
    }
}
#endif
