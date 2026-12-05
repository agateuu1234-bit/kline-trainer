// ios/Contracts/Sources/KlineTrainerContracts/UI/AnalyticsDistributionCardView.swift
// Spec: docs/superpowers/specs/2026-12-04-performance-analytics-design.md §4.3.4 (Card 2)

import SwiftUI

struct AnalyticsDistributionCardView: View {
    let summary: AnalyticsDistributionSummary
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            AnalyticsSectionHeader(title: "单局收益率分布", subtitle: "5 档收益结构")

            HStack(alignment: .bottom, spacing: 8) {
                ForEach(summary.buckets) { bucket in
                    bucketColumn(bucket)
                }
            }
            .frame(height: 108, alignment: .bottom)

            Rectangle()
                .fill(HomeSurfaceTheme.hairline(for: colorScheme))
                .frame(height: 1)

            HStack(spacing: 12) {
                comparisonPill(
                    label: "均赚",
                    value: summary.avgWinText,
                    valueColor: HomeSurfaceTheme.profitColor(for: colorScheme)
                )
                Spacer()
                comparisonPill(
                    label: "均亏",
                    value: summary.avgLossText,
                    valueColor: HomeSurfaceTheme.lossColor(for: colorScheme)
                )
            }
        }
        .padding(16)
        .analyticsCardSurface(colorScheme: colorScheme)
    }

    private func bucketColumn(_ bucket: AnalyticsDistributionBucket) -> some View {
        let barHeight: CGFloat = bucket.count == 0 ? 4 : max(12, CGFloat(bucket.heightRatio) * 66)
        return VStack(spacing: 5) {
            Text("\(bucket.count)")
                .font(.system(size: 11, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(
                    bucket.count == 0
                        ? HomeSurfaceTheme.tertiaryText(for: colorScheme)
                        : barColor(for: bucket.tone)
                )
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(barColor(for: bucket.tone).opacity(bucket.count == 0 ? 0.25 : 0.9))
                .frame(height: barHeight)
                .frame(maxWidth: .infinity)
            Text(bucket.label)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity)
    }

    private func comparisonPill(label: String, value: String, valueColor: Color) -> some View {
        HStack(spacing: 6) {
            Text(label)
                .font(.system(size: 11.5))
                .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
            Text(value)
                .font(.system(size: 13.5, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(value == "—" ? HomeSurfaceTheme.secondaryText(for: colorScheme) : valueColor)
        }
    }

    private func barColor(for tone: AnalyticsDistributionBucket.Tone) -> Color {
        switch tone {
        case .bigLoss:
            return HomeSurfaceTheme.lossColor(for: colorScheme)
        case .smallLoss:
            return HomeSurfaceTheme.lossColor(for: colorScheme).opacity(0.68)
        case .flat:
            return HomeSurfaceTheme.secondaryText(for: colorScheme)
        case .smallWin:
            return HomeSurfaceTheme.profitColor(for: colorScheme).opacity(0.68)
        case .bigWin:
            return HomeSurfaceTheme.profitColor(for: colorScheme)
        }
    }
}
