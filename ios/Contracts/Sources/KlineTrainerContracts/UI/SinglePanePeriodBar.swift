// ios/Contracts/Sources/KlineTrainerContracts/UI/SinglePanePeriodBar.swift
// D1.5：单屏顶部横排周期条 + 单屏去红框纯判定辅助。

import SwiftUI

public enum TrainingPanelHighlight {
    public static func shouldShowRedBorder(
        showsActivePanelHighlight: Bool,
        paneMode: PaneDisplayMode,
        panel: PanelId,
        activePanel: PanelId
    ) -> Bool {
        showsActivePanelHighlight && paneMode == .dual && panel == activePanel
    }
}

public enum SinglePanePeriodBarMetrics {
    public static let height: CGFloat = 30
    public static let compactLandscapeHeight: CGFloat = 25

    public static func height(isCompactLandscape: Bool) -> CGFloat {
        isCompactLandscape ? compactLandscapeHeight : height
    }
}

struct SinglePanePeriodBar: View {
    let periods: [Period]
    let currentPeriod: Period
    let onSelectPeriod: (Period) -> Void
    let onReturnToDual: () -> Void
    var barHeight: CGFloat = SinglePanePeriodBarMetrics.height

    private var isCompactBar: Bool {
        barHeight <= SinglePanePeriodBarMetrics.compactLandscapeHeight
    }

    var body: some View {
        HStack(spacing: 6) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(periods, id: \.self) { period in
                            periodButton(period)
                                .id(period)
                        }
                    }
                    .padding(.horizontal, 8)
                }
                .onAppear { proxy.scrollTo(currentPeriod, anchor: .center) }
                .onChange(of: currentPeriod) { _, next in
                    withAnimation(.easeInOut(duration: 0.15)) {
                        proxy.scrollTo(next, anchor: .center)
                    }
                }
            }
            Button(action: onReturnToDual) {
                Image(systemName: "arrow.down.right.and.arrow.up.left")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: min(24, barHeight))
            }
            .buttonStyle(.plain)
            .padding(.trailing, 6)
            .accessibilityLabel("返回双屏")
            .accessibilityIdentifier("singlePaneReturnToDualButton")
        }
        .frame(height: barHeight)
        .background(Color.secondary.opacity(0.08))
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("singlePanePeriodBar")
    }

    private func periodButton(_ period: Period) -> some View {
        let isSelected = (period == currentPeriod)
        return Button { onSelectPeriod(period) } label: {
            Text(period.shortLabel)
                .font(.system(size: isCompactBar ? 11 : 12, weight: isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                .padding(.horizontal, 8)
                .padding(.vertical, isCompactBar ? 2 : 4)
                .background(
                    RoundedRectangle(cornerRadius: 5)
                        .fill(isSelected ? Color.accentColor.opacity(0.14) : Color.clear)
                )
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("singlePanePeriodChip_\(period.rawValue)")
    }
}
