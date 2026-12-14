#if canImport(UIKit)
import SwiftUI
import UIKit

/// 横屏单行紧凑顶栏（34pt 高）：左区（返回 + 盲测标的 + ↩ 竖屏）、中区（5 项核心资金指标）、右区（⏱/📈/✏️/结束或退出）。
struct TrainingCompactLandscapeTopBar: View {
    let content: TrainingTopBarContent
    let colorScheme: ColorScheme
    var chartSkin: AppChartSkin = .default
    var copySanitizationMode: CopySanitizationMode = .default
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
    var onOpenAppearanceSheet: (() -> Void)?
    let onToggleDrawing: () -> Void
    let onEndSession: () -> Void

    private var sanitizer: DisplayTextSanitizer {
        DisplayTextSanitizer(skin: chartSkin, mode: copySanitizationMode)
    }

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
                    .frame(minHeight: 32)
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
        let baseScheme: AppColorScheme = colorScheme == .dark ? .dark : .light
        let palette = UIChartPalette.palette(for: chartSkin.effectiveColorScheme(for: baseScheme), skin: chartSkin)
        let pnlColor: Color = content.sessionPnLSign > 0
            ? Color(uiColor: palette.profitRed)
            : (content.sessionPnLSign < 0 ? Color(uiColor: palette.lossGreen) : .secondary)

        return HStack(spacing: 8) {
            compactMetric(sanitizer.topBarTotalCapitalLabel, content.totalCapital)
            compactMetric(sanitizer.topBarCompactCostLabel, content.holdingCostPerShare)
            compactMetric(sanitizer.topBarSharesLabel, content.sharesText)
            compactMetric(sanitizer.topBarPositionLabel, content.positionShort)
            VStack(spacing: 0) {
                Text(sanitizer.topBarCompactPnLLabel)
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

    private var endActionTint: Color {
        guard chartSkin != .normal else { return .red }
        let baseScheme: AppColorScheme = colorScheme == .dark ? .dark : .light
        let appPalette = AppPalette.palette(for: chartSkin.effectiveColorScheme(for: baseScheme), skin: chartSkin)
        return appPalette.skinTokens.chrome.destructiveActionTint.swiftUIColor
    }

    private var rightCluster: some View {
        HStack(spacing: 4) {
            if !isDrawingActive {
                Button(action: onOpenPeriodSheet) {
                    Image(systemName: "clock")
                        .font(.system(size: 15, weight: .medium))
                        .frame(width: 34, height: 32)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(sanitizer.topBarPeriodAccessibilityLabel)
                .accessibilityIdentifier("trainingPeriodButton")

                Button(action: onOpenIndicatorSheet) {
                    Image(systemName: "chart.xyaxis.line")
                        .font(.system(size: 15, weight: .medium))
                        .frame(width: 34, height: 32)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("指标")
                .accessibilityIdentifier("trainingIndicatorButton")

                if let onOpenAppearanceSheet {
                    Button(action: onOpenAppearanceSheet) {
                        Image(systemName: "paintpalette")
                            .font(.system(size: 15, weight: .medium))
                            .frame(width: 34, height: 32)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel(sanitizer.appearanceButtonAccessibilityLabel)
                    .accessibilityIdentifier("trainingAppearanceButton")
                }

                if showsDrawingShell {
                    Button(action: onToggleDrawing) {
                        Image(systemName: "pencil.tip.crop.circle")
                            .font(.system(size: 15, weight: .medium))
                            .frame(width: 34, height: 32)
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
                        .frame(minHeight: 32)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("退出画线")
            } else if showsTradeButtons {
                Button(action: onEndSession) {
                    Text("结束")
                        .font(.system(size: 14, weight: .medium))
                        .padding(.horizontal, 6)
                        .frame(minHeight: 32)
                        .contentShape(Rectangle())
                }
                .tint(endActionTint)
                .accessibilityLabel(sanitizer.topBarEndTrainingAccessibilityLabel)
            } else if isReview {
                Button(action: onEndSession) {
                    Text("结束")
                        .font(.system(size: 14, weight: .medium))
                        .padding(.horizontal, 6)
                        .frame(minHeight: 32)
                        .contentShape(Rectangle())
                }
                .tint(endActionTint)
                .accessibilityLabel(sanitizer.topBarEndReviewAccessibilityLabel)
            }
        }
        .fixedSize()
        .layoutPriority(1)
    }
}
#endif
