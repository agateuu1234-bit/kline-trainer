// ios/Contracts/Sources/KlineTrainerContracts/UI/AnalyticsExtremesCardView.swift
// Spec: docs/superpowers/specs/2026-12-04-performance-analytics-design.md §4.3.4 (Card 5)

import SwiftUI

struct AnalyticsExtremesCardView: View {
    let summary: AnalyticsExtremesSummary
    let onSelectRecord: (Int64) -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            AnalyticsSectionHeader(title: "最佳 / 最差单局回顾", subtitle: "点击直达复盘")

            if let flatMessage = summary.allFlatMessage {
                Text(flatMessage)
                    .font(.system(size: 12.5))
                    .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 18)
            } else {
                VStack(spacing: 8) {
                    ForEach(summary.bestSessions) { row in
                        extremeRowButton(row)
                    }
                    ForEach(summary.worstSessions) { row in
                        extremeRowButton(row)
                    }
                }
            }
        }
        .padding(16)
        .analyticsCardSurface(colorScheme: colorScheme)
    }

    private func extremeRowButton(_ row: AnalyticsExtremeSessionRow) -> some View {
        let accent = HomeSurfaceTheme.profitSemanticColor(for: row.profitSign, colorScheme: colorScheme)
        let badgeBg = row.isBest
            ? HomeSurfaceTheme.profitSoftBackground(for: colorScheme)
            : HomeSurfaceTheme.lossSoftBackground(for: colorScheme)

        return Button {
            onSelectRecord(row.recordId)
        } label: {
            HStack(spacing: 10) {
                Text(row.badgeLabel)
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(accent)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(badgeBg, in: Capsule())

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(row.stockName)
                            .font(.system(size: 13.5, weight: .bold))
                            .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
                        Text(row.stockCode)
                            .font(.system(size: 11.5))
                            .monospacedDigit()
                            .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
                        if row.isReviewed {
                            Text("已复盘")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(HomeSurfaceTheme.reviewSavedColor(for: colorScheme))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(
                                    HomeSurfaceTheme.reviewSavedSoftBackground(for: colorScheme),
                                    in: Capsule()
                                )
                        }
                    }
                    Text("\(row.startMonthText) · 最大回撤 \(row.drawdownText)")
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
                }

                Spacer(minLength: 6)

                VStack(alignment: .trailing, spacing: 2) {
                    Text(row.profitText)
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundStyle(accent)
                    Text(row.returnRateText)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(accent)
                }
                .monospacedDigit()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                HomeSurfaceTheme.mutedBackground(for: colorScheme).opacity(colorScheme == .dark ? 0.55 : 0.45),
                in: RoundedRectangle(cornerRadius: 13, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
