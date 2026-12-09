#if canImport(UIKit)
import SwiftUI
import UIKit

/// 横屏单行紧凑顶栏（约 35pt 高）：左区（返回 + 盲测标的 + ↩ 竖屏）、中区（5 项核心资金指标）、右区（⏱/📈/✏️/结束或退出）。
struct TrainingCompactLandscapeTopBar: View {
    let content: TrainingTopBarContent
    let colorScheme: ColorScheme
    let showsDrawingShell: Bool
    let isDrawingActive: Bool
    let showsTradeButtons: Bool
    let isReview: Bool
    let showsManualRotationButton: Bool
    let onBack: () -> Void
    let onRotateToPortrait: () -> Void
    let onOpenPeriodSheet: () -> Void
    let onOpenIndicatorSheet: () -> Void
    let onToggleDrawing: () -> Void
    let onEndSession: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            leftCluster
            Spacer(minLength: 4)
            metricsCluster
            Spacer(minLength: 4)
            rightCluster
        }
        .font(.system(size: 12))
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity)
        .frame(height: TrainingLayoutConfiguration.compactLandscapeTopBarHeight)
        .background(.bar, ignoresSafeAreaEdges: [.top, .horizontal])
        .overlay(alignment: .bottom) { Divider() }
    }

    private var leftCluster: some View {
        HStack(spacing: 6) {
            Button("返回", action: onBack)
                .font(.system(size: 12, weight: .medium))
                .fixedSize()
            Text(content.stockNameDisplay)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            if showsManualRotationButton {
                Button("↩ 竖屏", action: onRotateToPortrait)
                    .font(.system(size: 11, weight: .medium))
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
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

        return HStack(spacing: 10) {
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
        HStack(spacing: 8) {
            if !isDrawingActive {
                Button(action: onOpenPeriodSheet) {
                    Image(systemName: "clock")
                }
                .accessibilityLabel("本局周期")
                .accessibilityIdentifier("trainingPeriodButton")

                Button(action: onOpenIndicatorSheet) {
                    Image(systemName: "chart.xyaxis.line")
                }
                .accessibilityLabel("指标")
                .accessibilityIdentifier("trainingIndicatorButton")

                if showsDrawingShell {
                    Button(action: onToggleDrawing) {
                        Image(systemName: "pencil.tip.crop.circle")
                    }
                    .accessibilityLabel("画图")
                }
            }

            if showsDrawingShell && isDrawingActive {
                Button("退出", action: onToggleDrawing)
                    .font(.system(size: 12, weight: .medium))
                    .accessibilityLabel("退出画线")
            } else if showsTradeButtons {
                Button("结束", action: onEndSession)
                    .font(.system(size: 12, weight: .medium))
                    .tint(.red)
                    .accessibilityLabel("结束本局")
            } else if isReview {
                Button("结束", action: onEndSession)
                    .font(.system(size: 12, weight: .medium))
                    .tint(.red)
                    .accessibilityLabel("结束复盘")
            }
        }
        .fixedSize()
        .layoutPriority(1)
    }
}
#endif
