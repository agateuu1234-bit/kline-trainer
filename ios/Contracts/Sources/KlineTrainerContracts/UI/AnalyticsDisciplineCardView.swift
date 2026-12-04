// ios/Contracts/Sources/KlineTrainerContracts/UI/AnalyticsDisciplineCardView.swift
// Spec: docs/superpowers/specs/2026-12-04-performance-analytics-design.md §4.3.4 (Card 3)

import SwiftUI

struct AnalyticsDisciplineCardView: View {
    let discipline: AnalyticsDisciplineMetrics
    let sessionCount: Int
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            AnalyticsSectionHeader(title: "风控与复盘纪律", subtitle: "回撤 · 节奏 · 覆盖度")

            LazyVGrid(
                columns: [
                    GridItem(.flexible(), spacing: 10),
                    GridItem(.flexible(), spacing: 10),
                ],
                spacing: 10
            ) {
                drawdownTile
                streakTile
                tempoTile
                reviewCoverageTile
            }
        }
        .padding(16)
        .analyticsCardSurface(colorScheme: colorScheme)
    }

    private var drawdownTile: some View {
        tileContainer {
            Text("最深单局回撤")
                .font(.system(size: 11))
                .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
            Text(discipline.maxDrawdownText)
                .font(.system(size: 17, weight: .heavy))
                .monospacedDigit()
                .foregroundStyle(HomeSurfaceTheme.lossColor(for: colorScheme))
            progressBar(
                ratio: discipline.drawdownBarRatio,
                fill: HomeSurfaceTheme.lossColor(for: colorScheme)
            )
            Text(discipline.avgDrawdownText)
                .font(.system(size: 10.5))
                .monospacedDigit()
                .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
        }
    }

    private var streakTile: some View {
        tileContainer {
            Text("连胜 / 连败极值")
                .font(.system(size: 11))
                .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
            HStack(spacing: 4) {
                Text("\(discipline.maxWinStreak)")
                    .foregroundStyle(HomeSurfaceTheme.profitColor(for: colorScheme))
                Text("/")
                    .foregroundStyle(HomeSurfaceTheme.tertiaryText(for: colorScheme))
                Text("\(discipline.maxLossStreak)")
                    .foregroundStyle(HomeSurfaceTheme.lossColor(for: colorScheme))
            }
            .font(.system(size: 17, weight: .heavy))
            .monospacedDigit()
            Spacer(minLength: 4)
            Text("最大连胜 \(discipline.maxWinStreak) 局 · 连败 \(discipline.maxLossStreak) 局")
                .font(.system(size: 10.5))
                .monospacedDigit()
                .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
    }

    private var tempoTile: some View {
        tileContainer {
            Text("交易节奏 (买/卖均次)")
                .font(.system(size: 11))
                .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
            Text(discipline.tradeTempoText)
                .font(.system(size: 17, weight: .heavy))
                .monospacedDigit()
                .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
            Spacer(minLength: 4)
            Text("空仓观望 \(discipline.flatSessionCount) 局")
                .font(.system(size: 10.5))
                .monospacedDigit()
                .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
        }
    }

    private var reviewCoverageTile: some View {
        tileContainer {
            Text("复盘覆盖率")
                .font(.system(size: 11))
                .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
            Text(discipline.reviewCoverageText)
                .font(.system(size: 17, weight: .heavy))
                .monospacedDigit()
                .foregroundStyle(HomeSurfaceTheme.reviewSavedColor(for: colorScheme))
            progressBar(
                ratio: discipline.reviewCoverageRatio,
                fill: HomeSurfaceTheme.reviewSavedColor(for: colorScheme)
            )
            Text("已复盘 \(discipline.reviewedCount) / \(sessionCount) 局")
                .font(.system(size: 10.5))
                .monospacedDigit()
                .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
        }
    }

    private func tileContainer<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            content()
        }
        .frame(maxWidth: .infinity, minHeight: 84, alignment: .topLeading)
        .padding(11)
        .background(
            HomeSurfaceTheme.mutedBackground(for: colorScheme).opacity(colorScheme == .dark ? 0.55 : 0.45),
            in: RoundedRectangle(cornerRadius: 13, style: .continuous)
        )
    }

    private func progressBar(ratio: Double, fill: Color) -> some View {
        GeometryReader { proxy in
            let safeRatio = min(1, max(0, ratio))
            let fillWidth = safeRatio > 0 ? max(4, proxy.size.width * safeRatio) : 0
            ZStack(alignment: .leading) {
                Capsule().fill(HomeSurfaceTheme.hairline(for: colorScheme))
                if fillWidth > 0 {
                    Capsule().fill(fill).frame(width: fillWidth)
                }
            }
        }
        .frame(height: 5)
    }
}
