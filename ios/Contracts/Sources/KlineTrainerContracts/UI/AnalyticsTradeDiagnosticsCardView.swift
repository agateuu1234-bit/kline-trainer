// ios/Contracts/Sources/KlineTrainerContracts/UI/AnalyticsTradeDiagnosticsCardView.swift
// Spec: docs/superpowers/specs/2026-12-04-performance-analytics-design.md §4.3.4 (Card 4 — 方案 C 核心诊断)

import SwiftUI

struct AnalyticsTradeDiagnosticsCardView: View {
    let diagnostics: AnalyticsTradeDiagnostics
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            AnalyticsSectionHeader(title: "硬核逐笔诊断", subtitle: "FIFO 持仓 · 手续费磨损")
            holdingDurationSection
            Rectangle()
                .fill(HomeSurfaceTheme.hairline(for: colorScheme))
                .frame(height: 1)
            feeDragSection
        }
        .padding(16)
        .analyticsCardSurface(colorScheme: colorScheme)
    }

    private var holdingDurationSection: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("盈利持仓 vs 亏损死扛时长")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
                    Text("80 根 3m = 1 交易日 · 单局独立 FIFO 配对")
                        .font(.system(size: 10.5))
                        .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
                }
                Spacer(minLength: 6)
                verdictBadge
            }

            holdingBarRow(
                label: "盈利平仓均持",
                durationText: diagnostics.winDurationText,
                ratio: diagnostics.winBarRatio,
                color: HomeSurfaceTheme.profitColor(for: colorScheme)
            )
            holdingBarRow(
                label: "亏损平仓均扛",
                durationText: diagnostics.lossDurationText,
                ratio: diagnostics.lossBarRatio,
                color: HomeSurfaceTheme.lossColor(for: colorScheme)
            )

            HStack {
                Text("盈亏持仓比")
                    .font(.system(size: 11))
                    .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
                Spacer()
                Text(diagnostics.holdRatioText)
                    .font(.system(size: 12, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
            }
        }
    }

    private var verdictBadge: some View {
        let fg: Color
        let bg: Color
        switch diagnostics.holdVerdict {
        case .noBilateralSample:
            fg = HomeSurfaceTheme.secondaryText(for: colorScheme)
            bg = HomeSurfaceTheme.mutedBackground(for: colorScheme)
        case .takeProfitFastHoldLoss:
            fg = HomeSurfaceTheme.warningColor(for: colorScheme)
            bg = HomeSurfaceTheme.warningSoftBackground(for: colorScheme)
        case .balanced:
            fg = HomeSurfaceTheme.accentColor(for: colorScheme)
            bg = HomeSurfaceTheme.accentSoftBackground(for: colorScheme)
        case .cutLossHoldWin:
            fg = HomeSurfaceTheme.reviewSavedColor(for: colorScheme)
            bg = HomeSurfaceTheme.reviewSavedSoftBackground(for: colorScheme)
        }

        return Text(diagnostics.holdVerdict.label)
            .font(.system(size: 10.5, weight: .bold))
            .foregroundStyle(fg)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(bg, in: Capsule())
    }

    private func holdingBarRow(label: String, durationText: String, ratio: Double, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(label)
                    .font(.system(size: 11.5))
                    .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
                Spacer()
                Text(durationText)
                    .font(.system(size: 12.5, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(durationText == "—" ? HomeSurfaceTheme.secondaryText(for: colorScheme) : color)
            }
            GeometryReader { proxy in
                let safeRatio = min(1, max(0, ratio))
                let fillW = safeRatio > 0 ? max(6, proxy.size.width * safeRatio) : 0
                ZStack(alignment: .leading) {
                    Capsule().fill(HomeSurfaceTheme.mutedBackground(for: colorScheme))
                    if fillW > 0 {
                        Capsule().fill(color).frame(width: fillW)
                    }
                }
            }
            .frame(height: 6)
        }
    }

    private var feeDragSection: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("真实手续费磨损")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
                    Text("局均支出 \(diagnostics.avgFeePerSessionText)")
                        .font(.system(size: 10.5))
                        .monospacedDigit()
                        .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
                }
                Spacer()
                Text(diagnostics.totalFeesText)
                    .font(.system(size: 16, weight: .heavy))
                    .monospacedDigit()
                    .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
            }

            feeSplitBar

            HStack(spacing: 10) {
                feeStatPill(
                    title: diagnostics.feeToGrossProfitSubtitle,
                    value: diagnostics.feeToGrossProfitText
                )
                feeStatPill(
                    title: "综合成交费率",
                    value: diagnostics.blendedFeeBpText
                )
            }
        }
    }

    private var feeSplitBar: some View {
        VStack(alignment: .leading, spacing: 4) {
            GeometryReader { proxy in
                let commW = proxy.size.width * min(1, max(0, diagnostics.commissionShare))
                let dutyW = max(0, proxy.size.width - commW)
                ZStack(alignment: .leading) {
                    Capsule().fill(HomeSurfaceTheme.mutedBackground(for: colorScheme))
                    if diagnostics.totalFees > 1e-6 {
                        HStack(spacing: 0) {
                            Rectangle()
                                .fill(HomeSurfaceTheme.accentColor(for: colorScheme))
                                .frame(width: commW)
                            Rectangle()
                                .fill(HomeSurfaceTheme.warningColor(for: colorScheme))
                                .frame(width: dutyW)
                        }
                        .clipShape(Capsule())
                    }
                }
            }
            .frame(height: 6)

            HStack(spacing: 12) {
                legendDot(
                    label: "佣金 \(diagnostics.commissionPercentText)",
                    color: HomeSurfaceTheme.accentColor(for: colorScheme)
                )
                legendDot(
                    label: "印花税 \(diagnostics.stampDutyPercentText)",
                    color: HomeSurfaceTheme.warningColor(for: colorScheme)
                )
                Spacer()
            }
        }
    }

    private func legendDot(label: String, color: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(label)
                .font(.system(size: 10.5))
                .monospacedDigit()
                .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
        }
    }

    private func feeStatPill(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 10.5))
                .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
            Text(value)
                .font(.system(size: 14, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .background(
            HomeSurfaceTheme.mutedBackground(for: colorScheme).opacity(colorScheme == .dark ? 0.55 : 0.45),
            in: RoundedRectangle(cornerRadius: 11, style: .continuous)
        )
    }
}
