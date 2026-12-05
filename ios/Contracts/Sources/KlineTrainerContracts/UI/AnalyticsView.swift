// ios/Contracts/Sources/KlineTrainerContracts/UI/AnalyticsView.swift
// Spec: docs/superpowers/specs/2026-12-04-performance-analytics-design.md §4.3.4

import SwiftUI

public struct AnalyticsViewActions {
    public let onSelectRange: (AnalyticsRange) -> Void
    public let onSelectRecord: (Int64) -> Void
    public let onDismiss: () -> Void

    public init(
        onSelectRange: @escaping (AnalyticsRange) -> Void,
        onSelectRecord: @escaping (Int64) -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.onSelectRange = onSelectRange
        self.onSelectRecord = onSelectRecord
        self.onDismiss = onDismiss
    }
}

public struct AnalyticsView: View {
    private let content: AnalyticsContent
    private let isLoading: Bool
    private let errorMessage: String?
    private let actions: AnalyticsViewActions
    @Environment(\.colorScheme) private var colorScheme

    public init(
        content: AnalyticsContent,
        isLoading: Bool,
        errorMessage: String?,
        actions: AnalyticsViewActions
    ) {
        self.content = content
        self.isLoading = isLoading
        self.errorMessage = errorMessage
        self.actions = actions
    }

    public var body: some View {
        VStack(spacing: 0) {
            topNavigationBar
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    rangeSelector
                    statusBanners
                    if content.isEmpty {
                        emptyStateCard
                    } else {
                        AnalyticsEquityCardView(
                            overview: content.overview,
                            points: content.equityPoints
                        )
                        AnalyticsDistributionCardView(summary: content.distribution)
                        AnalyticsDisciplineCardView(
                            discipline: content.discipline,
                            sessionCount: content.sessionCount
                        )
                        AnalyticsTradeDiagnosticsCardView(diagnostics: content.diagnostics)
                        AnalyticsExtremesCardView(
                            summary: content.extremes,
                            onSelectRecord: actions.onSelectRecord
                        )
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 28)
            }
        }
        .background(HomeSurfaceTheme.canvasBackground(for: colorScheme).ignoresSafeArea())
        .navigationBarBackButtonHidden(true)
    }

    private var topNavigationBar: some View {
        HStack {
            Button(action: actions.onDismiss) {
                HStack(spacing: 3) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 13, weight: .semibold))
                    Text("首页")
                        .font(.system(size: 14, weight: .semibold))
                }
                .foregroundStyle(HomeSurfaceTheme.accentColor(for: colorScheme))
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Spacer()

            Text("战绩统计与分析")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))

            Spacer()

            Text("\(content.sessionCount) 局")
                .font(.system(size: 11.5, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(HomeSurfaceTheme.mutedBackground(for: colorScheme), in: Capsule())
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var rangeSelector: some View {
        HStack(spacing: 6) {
            ForEach(AnalyticsRange.allCases, id: \.self) { range in
                let isSelected = content.range == range
                Button {
                    actions.onSelectRange(range)
                } label: {
                    Text(range.label)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(
                            isSelected
                                ? HomeSurfaceTheme.cardBackground(for: colorScheme)
                                : HomeSurfaceTheme.secondaryText(for: colorScheme)
                        )
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background(
                            isSelected
                                ? HomeSurfaceTheme.primaryText(for: colorScheme)
                                : HomeSurfaceTheme.cardBackground(for: colorScheme),
                            in: Capsule()
                        )
                        .overlay(
                            Capsule().stroke(
                                isSelected
                                    ? HomeSurfaceTheme.primaryText(for: colorScheme)
                                    : HomeSurfaceTheme.hairline(for: colorScheme),
                                lineWidth: 1
                            )
                        )
                }
                .buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder
    private var statusBanners: some View {
        if isLoading {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("正在加载逐笔成交明细...")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                HomeSurfaceTheme.cardBackground(for: colorScheme),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
        }
        if let message = errorMessage {
            Text("逐笔诊断加载异常：\(message)（已保留基础战绩统计）")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(HomeSurfaceTheme.warningColor(for: colorScheme))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(
                    HomeSurfaceTheme.warningSoftBackground(for: colorScheme),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                )
        }
    }

    private var emptyStateCard: some View {
        VStack(spacing: 12) {
            Image(systemName: "chart.xyaxis.line")
                .font(.system(size: 30, weight: .semibold))
                .foregroundStyle(HomeSurfaceTheme.accentColor(for: colorScheme))
            Text("暂无已完成训练记录")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
            Text("先回首页完成一局训练，这里会自动生成资金净值曲线与逐笔诊断报告。")
                .font(.system(size: 12))
                .multilineTextAlignment(.center)
                .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
            Button(action: actions.onDismiss) {
                Text("返回首页")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 9)
                    .background(HomeSurfaceTheme.accentColor(for: colorScheme), in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 20)
        .padding(.vertical, 36)
        .analyticsCardSurface(colorScheme: colorScheme)
    }
}

struct AnalyticsSectionHeader: View {
    let title: String
    let subtitle: String
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
            Spacer()
            Text(subtitle)
                .font(.system(size: 11))
                .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
        }
    }
}

extension View {
    func analyticsCardSurface(colorScheme: ColorScheme) -> some View {
        background {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(HomeSurfaceTheme.cardBackground(for: colorScheme))
                .shadow(
                    color: colorScheme == .light ? HomeSurfaceTheme.cardShadowColor(for: colorScheme) : .clear,
                    radius: colorScheme == .light ? 8 : 0,
                    x: 0,
                    y: colorScheme == .light ? 3 : 0
                )
        }
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(HomeSurfaceTheme.hairline(for: colorScheme), lineWidth: 1)
        )
    }
}
