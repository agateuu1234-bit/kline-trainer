// ios/Contracts/Sources/KlineTrainerContracts/UI/ReviewControlBar.swift
// 复盘控件条（新需求10）：纯内容模型（host-可测）+ SwiftUI 薄壳（Catalyst 编译闸门）。
// 范式同 TradeActionBarContent/SettlementContent：内容 host 测，薄壳 #if canImport(UIKit)。

import Foundation

/// 复盘控件条动作。Hashable 供 SwiftUI ForEach id。
public enum ReviewControlAction: Hashable, Sendable { case step, jumpToEnd }

/// 复盘控件条单按钮（动作 + 文案）。
public struct ReviewControlButton: Equatable, Sendable {
    public let action: ReviewControlAction
    public let title: String
    public init(action: ReviewControlAction, title: String) { self.action = action; self.title = title }
}

/// 平台无关纯内容（host-可测）：决定复盘条显示哪些按钮 + 下单价文案。
/// `showsJumpToEnd=false` → [「下一根」]；`true` → [「下一根」, 「快进到结尾」]。
public struct ReviewControlBarContent: Equatable, Sendable {
    public let buttons: [ReviewControlButton]
    public let priceLabel: String
    public init(showsJumpToEnd: Bool, price: Double,
                chartSkin: AppChartSkin = .default,
                copySanitizationMode: CopySanitizationMode = .default) {
        let sanitizer = DisplayTextSanitizer(skin: chartSkin, mode: copySanitizationMode)
        var b = [ReviewControlButton(action: .step, title: sanitizer.reviewStepButtonTitle)]
        if showsJumpToEnd {
            b.append(ReviewControlButton(action: .jumpToEnd, title: sanitizer.reviewJumpToEndButtonTitle))
        }
        self.buttons = b
        // 复刻 TradeActionBarContent.init(price:) 的 formatter（sibling-decoupled，项目惯例=复制不共享）。
        let f = NumberFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.numberStyle = .decimal
        f.usesGroupingSeparator = true
        f.groupingSeparator = ","
        f.minimumFractionDigits = 2
        f.maximumFractionDigits = 2
        let body = f.string(from: NSNumber(value: price)) ?? String(format: "%.2f", price)
        self.priceLabel = sanitizer.orderPriceLabel(body)
    }
}

#if canImport(UIKit)
import SwiftUI

/// 复盘专用控件条 SwiftUI 薄壳：仅复盘可步进态显示（canAdvance && !canBuySell）。
/// 训练底栏样式（同 TradeActionBar）：[上图|下图]分段器 + 下单价 + 下一根（强调）+ [快进到结尾]。
/// 动作经单一 onAction 闭包上交；不含买/卖（非交易态）。
public struct ReviewControlBar: View {
    private let content: ReviewControlBarContent
    let upperPeriod: Period
    let lowerPeriod: Period
    @Binding var activePanel: PanelId
    private let paneMode: PaneDisplayMode
    private let visiblePanelPeriods: [(panel: PanelId, period: Period)]
    private let panelIntradayModes: [PanelId: IntradayChartMode]
    private let isCompactLandscape: Bool
    private let isSpaciousWidth: Bool
    private let landscapeHandedness: LandscapeHandedness
    private let onToggleLandscapeHandedness: (() -> Void)?
    private let horizontalSafeLeading: CGFloat
    private let horizontalSafeTrailing: CGFloat
    private let bottomSafeInset: CGFloat
    private let chartSkin: AppChartSkin
    private let copySanitizationMode: CopySanitizationMode
    private let onAction: (ReviewControlAction) -> Void
    @Environment(\.colorScheme) private var colorScheme

    public init(showsJumpToEnd: Bool, price: Double, upperPeriod: Period, lowerPeriod: Period,
                activePanel: Binding<PanelId>, paneMode: PaneDisplayMode = .dual,
                visiblePanelPeriods: [(panel: PanelId, period: Period)] = [],
                panelIntradayModes: [PanelId: IntradayChartMode] = [:],
                chartSkin: AppChartSkin = .default,
                copySanitizationMode: CopySanitizationMode = .default,
                isCompactLandscape: Bool = false,
                isSpaciousWidth: Bool = false,
                landscapeHandedness: LandscapeHandedness = .rightHanded,
                onToggleLandscapeHandedness: (() -> Void)? = nil,
                horizontalSafeLeading: CGFloat = 0,
                horizontalSafeTrailing: CGFloat = 0,
                bottomSafeInset: CGFloat = 0,
                onAction: @escaping (ReviewControlAction) -> Void) {
        self.content = ReviewControlBarContent(
            showsJumpToEnd: showsJumpToEnd,
            price: price,
            chartSkin: chartSkin,
            copySanitizationMode: copySanitizationMode
        )
        self.upperPeriod = upperPeriod
        self.lowerPeriod = lowerPeriod
        self._activePanel = activePanel
        self.paneMode = paneMode
        self.visiblePanelPeriods = visiblePanelPeriods
        self.panelIntradayModes = panelIntradayModes
        self.chartSkin = chartSkin
        self.copySanitizationMode = copySanitizationMode
        self.isCompactLandscape = isCompactLandscape
        self.isSpaciousWidth = isSpaciousWidth
        self.landscapeHandedness = landscapeHandedness
        self.onToggleLandscapeHandedness = onToggleLandscapeHandedness
        self.horizontalSafeLeading = horizontalSafeLeading
        self.horizontalSafeTrailing = horizontalSafeTrailing
        self.bottomSafeInset = bottomSafeInset
        self.onAction = onAction
    }

    private var panelAccent: Color {
        guard chartSkin != .normal else { return .red }
        let baseScheme: AppColorScheme = colorScheme == .dark ? .dark : .light
        return AppPalette.palette(for: chartSkin.effectiveColorScheme(for: baseScheme), skin: chartSkin)
            .skinTokens.chrome.activePanelAccent.swiftUIColor
    }

    public var body: some View {
        if isCompactLandscape {
            landscapeBody
        } else if isSpaciousWidth {
            padBody
        } else {
            portraitBody
        }
    }

    private var portraitBody: some View {
        HStack(spacing: 8) {
            periodSelectorView
            Text(content.priceLabel)
                .font(.system(size: 10.5)).foregroundStyle(.secondary)
                .lineLimit(1).fixedSize()
            ForEach(content.buttons, id: \.action) { btn in
                Button { onAction(btn.action) } label: {
                    Text(btn.title).lineLimit(1).minimumScaleFactor(0.8)
                }
                .frame(maxWidth: .infinity)
                .tint(.blue)
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.regular)
        .font(.system(size: 14).weight(.semibold))
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .frame(maxWidth: isSpaciousWidth ? 720 : .infinity)
        .frame(maxWidth: .infinity)
        // 与 TradeActionBar/DrawingBottomBar 共享同一固定高度（1a-iii 切片1 Task1 fix）→ 切换零跳动。
        .frame(height: BottomBarMetrics.height(isCompactLandscape: false))
        .background(.bar, ignoresSafeAreaEdges: [.bottom, .horizontal])
    }

    private var landscapeBody: some View {
        LandscapeSymmetricBottomBar(
            priceLabel: content.priceLabel,
            handedness: landscapeHandedness,
            horizontalSafeLeading: horizontalSafeLeading,
            horizontalSafeTrailing: horizontalSafeTrailing,
            bottomSafeInset: bottomSafeInset,
            selectorAndToggle: { selectorCluster },
            actionButtons: { reviewActionGroup }
        )
    }

    private var padBody: some View {
        PadSymmetricBottomBar(
            priceLabel: content.priceLabel,
            handedness: landscapeHandedness,
            horizontalSafeLeading: horizontalSafeLeading,
            horizontalSafeTrailing: horizontalSafeTrailing,
            selectorAndToggle: { selectorCluster },
            actionButtons: { padReviewActionGroup }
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

    private var reviewActionGroup: some View {
        HStack(spacing: 6) {
            ForEach(content.buttons, id: \.action) { btn in
                Button { onAction(btn.action) } label: {
                    Text(btn.title).lineLimit(1).minimumScaleFactor(0.8)
                }
                .tint(.blue)
            }
        }
    }

    private var padReviewActionGroup: some View {
        HStack(spacing: 8) {
            ForEach(content.buttons, id: \.action) { btn in
                Button { onAction(btn.action) } label: {
                    Text(btn.title)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .frame(minWidth: btn.action == .step ? 92 : 108)
                }
                .tint(.blue)
            }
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

    private var sanitizer: DisplayTextSanitizer {
        DisplayTextSanitizer(skin: chartSkin, mode: copySanitizationMode)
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

    @ViewBuilder
    private var periodSelectorView: some View {
        switch paneMode {
        case .dual:
            Picker("步进周期", selection: $activePanel) {
                Text(panelDisplayLabel(for: .upper, fallbackPeriod: upperPeriod)).tag(PanelId.upper)
                Text(panelDisplayLabel(for: .lower, fallbackPeriod: lowerPeriod)).tag(PanelId.lower)
            }
            .pickerStyle(.segmented)
            .frame(width: 104)
            .accessibilityLabel("步进周期")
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
            let items = effectivePanelPeriods
            if template.cellCount == 1 {
                let first = items.first
                let label = first.map { panelDisplayLabel(for: $0.panel, fallbackPeriod: $0.period) }
                    ?? panelDisplayLabel(for: .upper, fallbackPeriod: upperPeriod)
                singlePeriodPill(label: label)
            } else if items.count == 2 {
                Picker("步进周期", selection: $activePanel) {
                    ForEach(items, id: \.panel) { item in
                        Text(panelDisplayLabel(for: item.panel, fallbackPeriod: item.period)).tag(item.panel)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 104)
                .accessibilityLabel("步进周期")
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
                .accessibilityLabel("步进周期 \(activePeriodLabel)")
            }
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
            .accessibilityLabel("步进周期 \(label)")
    }
}
#endif
