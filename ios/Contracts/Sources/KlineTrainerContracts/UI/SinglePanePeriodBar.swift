// ios/Contracts/Sources/KlineTrainerContracts/UI/SinglePanePeriodBar.swift
// D1.5：单屏顶部横排周期条 + 单屏去红框纯判定辅助。

import SwiftUI

public enum TrainingPanelHighlight {
    public static func shouldShowRedBorder(
        showsActivePanelHighlight: Bool,
        paneMode: PaneDisplayMode,
        panel: PanelId,
        activePanel: PanelId,
        isTemporarilyZoomedFromMultiGrid: Bool = false
    ) -> Bool {
        guard showsActivePanelHighlight, panel == activePanel else { return false }
        return paneMode.isMultiPanel || isTemporarilyZoomedFromMultiGrid
    }
}

public enum SinglePanePeriodBarMetrics {
    public static let height: CGFloat = 30
    public static let compactLandscapeHeight: CGFloat = 24

    public static func height(isCompactLandscape: Bool) -> CGFloat {
        isCompactLandscape ? compactLandscapeHeight : height
    }
}

struct SinglePanePeriodBar: View {
    let periods: [Period]
    let currentPeriod: Period
    let onSelectPeriod: (Period) -> Void
    let onReturnToDual: (() -> Void)?
    var isTemporarilyZoomedFromMultiGrid: Bool = false
    var barHeight: CGFloat = SinglePanePeriodBarMetrics.height
    var horizontalLeadingInset: CGFloat = 0
    var horizontalTrailingInset: CGFloat = 0

    private var isCompactBar: Bool {
        barHeight <= SinglePanePeriodBarMetrics.compactLandscapeHeight
    }

    var body: some View {
        ZStack {
            if let onReturnToDual {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture(perform: onReturnToDual)
            } else {
                Color.clear
            }

            HStack(spacing: 6) {
                ScrollViewReader { proxy in
                    let scroll = ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 4) {
                            ForEach(periods, id: \.self) { period in
                                periodButton(period)
                                    .id(period)
                            }
                        }
                        .padding(.horizontal, 8)
                        // Absorb empty seam gaps between period pills so near-chip misses don't exit single-pane.
                        .contentShape(Rectangle())
                        .onTapGesture {}
                    }
                    .onAppear { proxy.scrollTo(currentPeriod, anchor: .center) }
                    .onChange(of: currentPeriod) { _, next in
                        withAnimation(.easeInOut(duration: 0.15)) {
                            proxy.scrollTo(next, anchor: .center)
                        }
                    }

                    if let onReturnToDual {
                        scroll
                            .contentShape(Rectangle())
                            .onTapGesture(perform: onReturnToDual)
                    } else {
                        scroll
                    }
                }
                if let onReturnToDual {
                    Button(action: onReturnToDual) {
                        Image(systemName: isTemporarilyZoomedFromMultiGrid
                              ? "square.grid.2x2"
                              : "arrow.down.right.and.arrow.up.left")
                            .font(.system(size: isCompactBar ? 14 : 13, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 36, height: barHeight)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.trailing, 4)
                    .accessibilityLabel(isTemporarilyZoomedFromMultiGrid ? "还原多宫格" : "返回双屏")
                    .accessibilityIdentifier("singlePaneReturnToDualButton")
                }
            }
        }
        .padding(.leading, horizontalLeadingInset)
        .padding(.trailing, horizontalTrailingInset)
        .frame(height: barHeight)
        .background(Color.secondary.opacity(0.08), ignoresSafeAreaEdges: .horizontal)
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
