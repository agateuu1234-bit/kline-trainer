// ios/Contracts/Sources/KlineTrainerContracts/UI/HistoryActionSheet.swift
// Spec: kline_trainer_modules_v1.4.md §U6 + docs/superpowers/specs/2026-12-04-home-settings-cache-ui-upgrade-design.md §4.3
//
// 屏幕居中操作弹窗：半透明遮罩（点击取消）+ 居中 .regularMaterial 卡片（maxWidth: 306, cornerRadius: 22），
// 展示股票名/代码、副标题、3 列紧凑摘要条（本局盈亏/最大回撤/买卖次数）以及带图标复盘/再次训练按钮。

import SwiftUI

public struct HistoryActionSheet: View {
    private let content: HistoryActionContent
    private let hasResumableReplay: Bool
    private let hasReviewInProgress: Bool
    private let onReview: () -> Void
    private let onReplay: () -> Void
    private let onRestartReplay: (() -> Void)?
    private let onCancel: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    public init(record: TrainingRecord,
                hasResumableReplay: Bool,
                hasReviewInProgress: Bool,
                onReview: @escaping () -> Void,
                onReplay: @escaping () -> Void,
                onRestartReplay: (() -> Void)? = nil,
                onCancel: @escaping () -> Void) {
        self.content = HistoryActionContent(record: record)
        self.hasResumableReplay = hasResumableReplay
        self.hasReviewInProgress = hasReviewInProgress
        self.onReview = onReview
        self.onReplay = onReplay
        self.onRestartReplay = onRestartReplay
        self.onCancel = onCancel
    }

    public nonisolated static func replayButtonTitle(hasResumableReplay: Bool) -> String {
        hasResumableReplay ? "返回训练" : "再次训练"
    }

    public nonisolated static func reviewButtonTitle(inProgress: Bool) -> String {
        inProgress ? "返回复盘" : "复盘"
    }

    public var body: some View {
        ZStack {
            HomeSurfaceTheme.overlayBackdrop(for: colorScheme)
                .ignoresSafeArea()
                .onTapGesture { onCancel() }

            VStack(spacing: 0) {
                headerSection
                summaryStrip
                    .padding(.top, 14)
                    .padding(.bottom, 16)
                actionButtons
            }
            .padding(20)
            .frame(maxWidth: 306)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .stroke(HomeSurfaceTheme.hairlineStrong(for: colorScheme), lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.55 : 0.22), radius: 24, x: 0, y: 12)
        }
    }

    private var headerSection: some View {
        VStack(spacing: 3) {
            HStack(spacing: 5) {
                Text(content.stockName)
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
                Text(content.stockCode)
                    .font(.system(size: 15, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(content.title)

            Text(content.subtitle)
                .font(.system(size: 12))
                .monospacedDigit()
                .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
        }
    }

    private var summaryStrip: some View {
        HStack(spacing: 4) {
            metricColumn(
                label: "本局盈亏",
                value: content.profitText,
                valueColor: HomeSurfaceTheme.profitSemanticColor(for: content.profitSign, colorScheme: colorScheme)
            )
            metricColumn(
                label: "最大回撤",
                value: content.maxDrawdownText,
                valueColor: HomeSurfaceTheme.primaryText(for: colorScheme)
            )
            metricColumn(
                label: "买卖次数",
                value: content.tradesSummaryText,
                valueColor: HomeSurfaceTheme.primaryText(for: colorScheme)
            )
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 8)
        .background(Color.gray.opacity(0.12), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
    }

    private func metricColumn(label: String, value: String, valueColor: Color) -> some View {
        VStack(spacing: 2) {
            Text(label)
                .font(.system(size: 10.5))
                .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
            Text(value)
                .font(.system(size: 12.5, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(valueColor)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity)
    }

    private var actionButtons: some View {
        VStack(spacing: 10) {
            actionButton(
                title: Self.reviewButtonTitle(inProgress: hasReviewInProgress),
                systemImage: "chart.line.uptrend.xyaxis",
                isPrimary: true,
                action: onReview
            )
            actionButton(
                title: Self.replayButtonTitle(hasResumableReplay: hasResumableReplay),
                systemImage: "arrow.counterclockwise",
                isPrimary: false,
                action: onReplay
            )
            if hasResumableReplay, let onRestartReplay {
                actionButton(
                    title: "从头重新开始重投",
                    systemImage: "arrow.uturn.backward.circle",
                    isPrimary: false,
                    action: onRestartReplay
                )
            }
        }
    }

    private func actionButton(
        title: String,
        systemImage: String,
        isPrimary: Bool,
        action: @escaping () -> Void
    ) -> some View {
        let fg = isPrimary
            ? HomeSurfaceTheme.accentColor(for: colorScheme)
            : HomeSurfaceTheme.primaryText(for: colorScheme)
        let bg = isPrimary
            ? HomeSurfaceTheme.accentSoftBackground(for: colorScheme)
            : HomeSurfaceTheme.cardBackground(for: colorScheme)
        let border = isPrimary
            ? HomeSurfaceTheme.accentColor(for: colorScheme).opacity(0.25)
            : HomeSurfaceTheme.hairlineStrong(for: colorScheme)

        return Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: systemImage)
                    .font(.system(size: 15, weight: .semibold))
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .opacity(0.7)
            }
            .foregroundStyle(fg)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(bg, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .stroke(border, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }
}

#if DEBUG
fileprivate extension TrainingRecord {
    static func preview() -> TrainingRecord {
        TrainingRecord(
            id: 1,
            trainingSetFilename: "preview.sqlite",
            createdAt: 1_700_000_000,
            stockCode: "600519",
            stockName: "贵州茅台",
            startYear: 2021,
            startMonth: 8,
            totalCapital: 102_345.67,
            profit: 2_345.67,
            returnRate: 0.0234,
            maxDrawdown: -0.0832,
            buyCount: 4,
            sellCount: 3,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true),
            finalTick: 1000
        )
    }
}

#Preview {
    HistoryActionSheet(
        record: .preview(),
        hasResumableReplay: false,
        hasReviewInProgress: false,
        onReview: {},
        onReplay: {},
        onCancel: {}
    )
}
#endif
