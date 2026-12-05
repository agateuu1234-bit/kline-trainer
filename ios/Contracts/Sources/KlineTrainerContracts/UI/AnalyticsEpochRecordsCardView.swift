// ios/Contracts/Sources/KlineTrainerContracts/UI/AnalyticsEpochRecordsCardView.swift
// Spec: docs/superpowers/specs/2026-12-05-training-epoch-archive-design.md §5.2.6

import SwiftUI

struct AnalyticsEpochRecordsCardView: View {
    let rows: [EpochSessionRow]
    let onSelectRecord: (Int64) -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            AnalyticsSectionHeader(
                title: "本期全部对局",
                subtitle: "共 \(rows.count) 局 · 点击可复盘或再练"
            )

            if rows.isEmpty {
                Text("本存档暂无对局明细")
                    .font(.system(size: 12))
                    .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 14)
            } else {
                LazyVStack(spacing: 8) {
                    ForEach(rows) { row in
                        Button {
                            onSelectRecord(row.id)
                        } label: {
                            sessionRowCard(row)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(16)
        .analyticsCardSurface(colorScheme: colorScheme)
    }

    private func sessionRowCard(_ row: EpochSessionRow) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                HStack(spacing: 4) {
                    Text(row.stockName)
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
                    Text(row.stockCode)
                        .font(.system(size: 11.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
                }
                Spacer(minLength: 6)
                Text(row.profitAndRateText)
                    .font(.system(size: 13.5, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(
                        HomeSurfaceTheme.profitSemanticColor(for: row.profitSign, colorScheme: colorScheme)
                    )
            }

            HStack(spacing: 6) {
                Text("\(row.dateTimeText) · 起点 \(row.startMonthText)")
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
                Spacer(minLength: 6)
                Text("结算 \(row.settledCapitalText)")
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
                markerBadge(row.reviewMarker)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            HomeSurfaceTheme.mutedBackground(for: colorScheme).opacity(colorScheme == .dark ? 0.55 : 0.45),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
    }

    @ViewBuilder
    private func markerBadge(_ marker: ReviewMarker) -> some View {
        switch marker {
        case .saved:
            Text("已复盘")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(HomeSurfaceTheme.reviewSavedColor(for: colorScheme))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(HomeSurfaceTheme.reviewSavedSoftBackground(for: colorScheme), in: Capsule())
        case .inProgress:
            Text("复盘中")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(HomeSurfaceTheme.reviewProgressColor(for: colorScheme))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(HomeSurfaceTheme.reviewProgressSoftBackground(for: colorScheme), in: Capsule())
        case .none:
            EmptyView()
        }
    }
}
