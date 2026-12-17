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
    var intradayMode: IntradayChartMode = .off
    let onSelectPeriod: (Period) -> Void
    var onSelectIntradayMode: ((IntradayChartMode) -> Void)? = nil
    let onReturnToDual: (() -> Void)?
    var isTemporarilyZoomedFromMultiGrid: Bool = false
    var barHeight: CGFloat = SinglePanePeriodBarMetrics.height
    var horizontalLeadingInset: CGFloat = 0
    var horizontalTrailingInset: CGFloat = 0
    var chartSkin: AppChartSkin = .default
    var copySanitizationMode: CopySanitizationMode = .default

    private var sanitizer: DisplayTextSanitizer {
        DisplayTextSanitizer(skin: chartSkin, mode: copySanitizationMode)
    }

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
                            if onSelectIntradayMode != nil {
                                intradayButton(.oneDay)
                                    .id("intraday_\(IntradayChartMode.oneDay.rawValue)")
                                intradayButton(.fiveDay)
                                    .id("intraday_\(IntradayChartMode.fiveDay.rawValue)")
                                Divider()
                                    .frame(height: isCompactBar ? 12 : 14)
                                    .padding(.horizontal, 2)
                            }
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
                    .onAppear {
                        if intradayMode.isActive {
                            proxy.scrollTo("intraday_\(intradayMode.rawValue)", anchor: .center)
                        } else {
                            proxy.scrollTo(currentPeriod, anchor: .center)
                        }
                    }
                    .onChange(of: currentPeriod) { _, next in
                        guard !intradayMode.isActive else { return }
                        withAnimation(.easeInOut(duration: 0.15)) {
                            proxy.scrollTo(next, anchor: .center)
                        }
                    }
                    .onChange(of: intradayMode) { _, next in
                        withAnimation(.easeInOut(duration: 0.15)) {
                            if next.isActive {
                                proxy.scrollTo("intraday_\(next.rawValue)", anchor: .center)
                            } else {
                                proxy.scrollTo(currentPeriod, anchor: .center)
                            }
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

    private func intradayButton(_ mode: IntradayChartMode) -> some View {
        let isSelected = (intradayMode == mode)
        let title = sanitizer.intradayShortLabel(for: mode)
        let identifier = mode == .oneDay
            ? "singlePaneIntradayOneDayChip"
            : "singlePaneIntradayFiveDayChip"
        return Button { onSelectIntradayMode?(mode) } label: {
            Text(title)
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
        .accessibilityIdentifier(identifier)
    }

    private func periodButton(_ period: Period) -> some View {
        let isSelected = (!intradayMode.isActive && period == currentPeriod)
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
