#if canImport(UIKit)
import SwiftUI
import UIKit

/// 横屏单行紧凑顶栏（40pt 高）：左区（返回 + 盲测标的 + ↩ 竖屏）、中区（5 项核心资金指标）、右区（放大点击区的 ⏱/📈/✏️/结束或退出）。
struct TrainingCompactLandscapeTopBar: View {
    let content: TrainingTopBarContent
    let colorScheme: ColorScheme
    let showsDrawingShell: Bool
    let isDrawingActive: Bool
    let showsTradeButtons: Bool
    let isReview: Bool
    let showsManualRotationButton: Bool
    var horizontalSafeLeading: CGFloat = 0
    var horizontalSafeTrailing: CGFloat = 0
    let onBack: () -> Void
    let onRotateToPortrait: () -> Void
    let onOpenPeriodSheet: () -> Void
    let onOpenIndicatorSheet: () -> Void
    let onToggleDrawing: () -> Void
    let onEndSession: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            leftCluster
            Spacer(minLength: 4)
            metricsCluster
            Spacer(minLength: 4)
            rightCluster
        }
        .font(.system(size: 12))
        .padding(.leading, max(10, horizontalSafeLeading))
        .padding(.trailing, max(10, horizontalSafeTrailing))
        .frame(maxWidth: .infinity)
        .frame(height: TrainingLayoutConfiguration.compactLandscapeTopBarHeight)
        .background(.bar, ignoresSafeAreaEdges: [.top, .horizontal])
        .overlay(alignment: .bottom) { Divider() }
    }

    private var leftCluster: some View {
        HStack(spacing: 6) {
            Button(action: onBack) {
                Text("返回")
                    .font(.system(size: 14, weight: .medium))
                    .padding(.horizontal, 4)
                    .frame(minHeight: 36)
                    .contentShape(Rectangle())
            }
            .fixedSize()
            Text(content.stockNameDisplay)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            if showsManualRotationButton {
                Button("↩ 竖屏", action: onRotateToPortrait)
                    .font(.system(size: 11.5, weight: .medium))
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize()
                    .accessibilityLabel("切换竖屏")
                    .accessibilityIdentifier("trainingOrientationToggleButton")
            }
        }
        .layoutPriority(1)
    }

    private var metricsCluster: some View {
        let palette = UIChartPalette.forScheme(colorScheme == .dark ? .dark : .light)
        let pnlColor: Color = content.sessionPnLSign > 0
            ? Color(uiColor: palette.profitRed)
            : (content.sessionPnLSign < 0 ? Color(uiColor: palette.lossGreen) : .secondary)

        return HStack(spacing: 8) {
            compactMetric("总资金", content.totalCapital)
            compactMetric("成本", content.holdingCostPerShare)
            compactMetric("股数", content.sharesText)
            compactMetric("仓位", content.positionShort)
            VStack(spacing: 0) {
                Text("盈亏")
                    .font(.system(size: 8.5))
                    .foregroundStyle(.secondary)
                HStack(spacing: 3) {
                    Text(content.sessionPnLAmount)
                    Text(content.sessionPnLPercent)
                }
                .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(pnlColor)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            }
        }
        .layoutPriority(0)
    }

    private func compactMetric(_ label: String, _ value: String) -> some View {
        VStack(spacing: 0) {
            Text(label)
                .font(.system(size: 8.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(value)
                .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.65)
        }
    }

    private var rightCluster: some View {
        HStack(spacing: 4) {
            if !isDrawingActive {
                Button(action: onOpenPeriodSheet) {
                    Image(systemName: "clock")
                        .font(.system(size: 16, weight: .medium))
                        .frame(width: 36, height: 36)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("本局周期")
                .accessibilityIdentifier("trainingPeriodButton")

                Button(action: onOpenIndicatorSheet) {
                    Image(systemName: "chart.xyaxis.line")
                        .font(.system(size: 16, weight: .medium))
                        .frame(width: 36, height: 36)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("指标")
                .accessibilityIdentifier("trainingIndicatorButton")

                if showsDrawingShell {
                    Button(action: onToggleDrawing) {
                        Image(systemName: "pencil.tip.crop.circle")
                            .font(.system(size: 16, weight: .medium))
                            .frame(width: 36, height: 36)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("画图")
                }
            }

            if showsDrawingShell && isDrawingActive {
                Button(action: onToggleDrawing) {
                    Text("退出")
                        .font(.system(size: 14, weight: .medium))
                        .padding(.horizontal, 6)
                        .frame(minHeight: 36)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("退出画线")
            } else if showsTradeButtons {
                Button(action: onEndSession) {
                    Text("结束")
                        .font(.system(size: 14, weight: .medium))
                        .padding(.horizontal, 6)
                        .frame(minHeight: 36)
                        .contentShape(Rectangle())
                }
                .tint(.red)
                .accessibilityLabel("结束本局")
            } else if isReview {
                Button(action: onEndSession) {
                    Text("结束")
                        .font(.system(size: 14, weight: .medium))
                        .padding(.horizontal, 6)
                        .frame(minHeight: 36)
                        .contentShape(Rectangle())
                }
                .tint(.red)
                .accessibilityLabel("结束复盘")
            }
        }
        .fixedSize()
        .layoutPriority(1)
    }
}
#endif
