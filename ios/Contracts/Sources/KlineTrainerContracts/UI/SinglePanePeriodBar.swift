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
}

struct SinglePanePeriodBar: View {
    let periods: [Period]
    let currentPeriod: Period
    let showsReturnToDual: Bool
    let onSelectPeriod: (Period) -> Void
    let onReturnToDual: () -> Void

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
            if showsReturnToDual {
                Button(action: onReturnToDual) {
                    Image(systemName: "arrow.down.right.and.arrow.up.left")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 24)
                }
                .buttonStyle(.plain)
                .padding(.trailing, 6)
                .accessibilityLabel("返回双屏")
                .accessibilityIdentifier("singlePaneReturnToDualButton")
            }
        }
        .frame(height: SinglePanePeriodBarMetrics.height)
        .background(Color.secondary.opacity(0.08))
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("singlePanePeriodBar")
    }

    private func periodButton(_ period: Period) -> some View {
        let isSelected = (period == currentPeriod)
        return Button { onSelectPeriod(period) } label: {
            Text(period.shortLabel)
                .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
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
