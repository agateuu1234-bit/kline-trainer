// ios/Contracts/Sources/KlineTrainerContracts/UI/HomeAssetCardView.swift
// Spec: docs/superpowers/specs/2026-12-04-home-settings-cache-ui-upgrade-design.md §4.2.2
//
// 首页资产驾驶舱卡片 + 迷你走势图（Sparkline）SwiftUI 视图拆分。

import SwiftUI

public struct HomeAssetCardView: View {
    private let content: HomeContent
    @Binding private var isPrivacyHidden: Bool
    private let onOpenInitialCapital: () -> Void
    private let onOpenAnalytics: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    public init(
        content: HomeContent,
        isPrivacyHidden: Binding<Bool>,
        onOpenInitialCapital: @escaping () -> Void,
        onOpenAnalytics: @escaping () -> Void = {}
    ) {
        self.content = content
        self._isPrivacyHidden = isPrivacyHidden
        self.onOpenInitialCapital = onOpenInitialCapital
        self.onOpenAnalytics = onOpenAnalytics
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            topRow
            mainBalanceRow
                .padding(.top, 8)
                .padding(.bottom, 14)
            kpiStrip
            if content.isCapitalExhausted {
                capitalExhaustedBanner
                    .padding(.top, 12)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .padding(.bottom, 14)
        .background {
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

    private var topRow: some View {
        HStack {
            HStack(spacing: 6) {
                Text("总资金 (CNY)")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
                if let badge = content.activeEpochBadgeText, !badge.isEmpty {
                    Text(badge)
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(HomeSurfaceTheme.accentColor(for: colorScheme))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(HomeSurfaceTheme.accentSoftBackground(for: colorScheme), in: Capsule())
                        .lineLimit(1)
                }
                Button {
                    isPrivacyHidden.toggle()
                } label: {
                    Image(systemName: isPrivacyHidden ? "eye.slash" : "eye")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
                        .padding(4)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isPrivacyHidden ? "显示资金" : "隐藏资金")
            }
            Spacer()
            returnPill
        }
    }

    private var returnPill: some View {
        let sign = content.cumulativeReturnSign
        let textColor = isPrivacyHidden || sign == .zero
            ? HomeSurfaceTheme.secondaryText(for: colorScheme)
            : HomeSurfaceTheme.profitSemanticColor(for: sign, colorScheme: colorScheme)
        let bgColor = isPrivacyHidden
            ? HomeSurfaceTheme.mutedBackground(for: colorScheme)
            : HomeSurfaceTheme.profitPillBackground(for: sign, colorScheme: colorScheme)

        return Text(returnPillLabel(for: sign))
            .font(.system(size: 11, weight: .bold))
            .monospacedDigit()
            .foregroundStyle(textColor)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(bgColor, in: Capsule())
    }

    private func returnPillLabel(for sign: ProfitSign) -> String {
        guard !isPrivacyHidden else { return HomeContent.PrivacyMask.rate }
        switch sign {
        case .positive: return "↗ \(content.cumulativeReturnRateText)"
        case .negative: return "↘ \(content.cumulativeReturnRateText)"
        case .zero: return content.cumulativeReturnRateText
        }
    }

    private var mainBalanceRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .bottom, spacing: 10) {
                Text(isPrivacyHidden ? HomeContent.PrivacyMask.balance : content.totalCapital)
                    .font(.system(size: 28, weight: .heavy))
                    .monospacedDigit()
                    .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Spacer(minLength: 6)
                HomeSparklineCanvas(sparkline: content.sparkline)
                    .frame(width: 104, height: 44)
            }

            HStack(spacing: 8) {
                HStack(spacing: 4) {
                    Text("较初始资金")
                        .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
                    Text(isPrivacyHidden ? HomeContent.PrivacyMask.delta : content.capitalDeltaText)
                        .fontWeight(.bold)
                        .monospacedDigit()
                        .foregroundStyle(deltaColor)
                }
                .font(.system(size: 11))

                Spacer(minLength: 6)

                analyticsCapsuleButton
            }
        }
    }

    private var analyticsCapsuleButton: some View {
        Button(action: onOpenAnalytics) {
            HStack(spacing: 4) {
                Image(systemName: "chart.bar.xaxis")
                    .font(.system(size: 10.5, weight: .semibold))
                Text("战绩分析")
                    .font(.system(size: 11, weight: .bold))
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .bold))
            }
            .foregroundStyle(HomeSurfaceTheme.accentColor(for: colorScheme))
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(HomeSurfaceTheme.accentSoftBackground(for: colorScheme), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private var deltaColor: Color {
        guard !isPrivacyHidden else {
            return HomeSurfaceTheme.secondaryText(for: colorScheme)
        }
        return HomeSurfaceTheme.profitSemanticColor(for: content.capitalDeltaSign, colorScheme: colorScheme)
    }

    private var kpiStrip: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(HomeSurfaceTheme.hairline(for: colorScheme))
                .frame(height: 1)
                .padding(.bottom, 11)

            HStack(spacing: 0) {
                kpiColumn(label: "总局次", value: content.totalSessions)
                kpiDivider
                kpiColumn(label: "胜率", value: content.winRate)
                kpiDivider
                Button(action: onOpenInitialCapital) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 3) {
                            Text("初始资金")
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9, weight: .semibold))
                        }
                        .font(.system(size: 11))
                        .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))

                        Text(content.initialCapitalShort)
                            .font(.system(size: 15, weight: .bold))
                            .monospacedDigit()
                            .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func kpiColumn(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
            Text(value)
                .font(.system(size: 15, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 6)
    }

    private var kpiDivider: some View {
        Rectangle()
            .fill(HomeSurfaceTheme.hairline(for: colorScheme))
            .frame(width: 1, height: 28)
    }

    private var capitalExhaustedBanner: some View {
        Button(action: onOpenInitialCapital) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11.5))
                Text("当前可用资金已耗尽，请重置资金开启新期")
                    .font(.system(size: 11.5, weight: .semibold))
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .bold))
            }
            .foregroundStyle(HomeSurfaceTheme.profitColor(for: colorScheme))
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(HomeSurfaceTheme.profitSoftBackground(for: colorScheme), in: RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
    }
}

public struct HomeSparklineCanvas: View {
    private let sparkline: HomeSparkline
    @Environment(\.colorScheme) private var colorScheme

    public init(sparkline: HomeSparkline) {
        self.sparkline = sparkline
    }

    public var body: some View {
        Canvas { context, size in
            if sparkline.isEmpty {
                let baseline = emptyBaselinePath(in: size)
                context.stroke(
                    baseline,
                    with: .color(HomeSurfaceTheme.tertiaryText(for: colorScheme).opacity(0.45)),
                    style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [4, 4])
                )
                return
            }
            let coords = mappedPoints(in: size)
            let stroke = strokeColor
            if coords.count >= 2 {
                let area = fillPath(for: coords, height: size.height)
                context.fill(
                    area,
                    with: .linearGradient(
                        Gradient(colors: [stroke.opacity(0.28), stroke.opacity(0.0)]),
                        startPoint: .zero,
                        endPoint: CGPoint(x: 0, y: size.height)
                    )
                )
                context.stroke(
                    linePath(for: coords),
                    with: .color(stroke),
                    style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round)
                )
            }
            if let last = coords.last {
                let dotRect = CGRect(x: last.x - 2.75, y: last.y - 2.75, width: 5.5, height: 5.5)
                context.fill(Path(ellipseIn: dotRect), with: .color(stroke))
            }
        }
    }

    private var strokeColor: Color {
        switch sparkline.trendSign {
        case .positive: return HomeSurfaceTheme.profitColor(for: colorScheme)
        case .negative: return HomeSurfaceTheme.lossColor(for: colorScheme)
        case .zero: return HomeSurfaceTheme.secondaryText(for: colorScheme)
        }
    }

    private func emptyBaselinePath(in size: CGSize) -> Path {
        Path { p in
            p.move(to: CGPoint(x: 2, y: size.height * 0.5))
            p.addLine(to: CGPoint(x: max(2, size.width - 2), y: size.height * 0.5))
        }
    }

    private func mappedPoints(in size: CGSize) -> [CGPoint] {
        let padX: CGFloat = 3, padY: CGFloat = 5
        let usableW = max(1, size.width - padX * 2), usableH = max(1, size.height - padY * 2)
        return sparkline.points.map {
            CGPoint(x: padX + CGFloat($0.x) * usableW, y: (size.height - padY) - CGFloat($0.y) * usableH)
        }
    }

    private func linePath(for coords: [CGPoint]) -> Path {
        Path { path in
            guard let first = coords.first else { return }
            path.move(to: first)
            for pt in coords.dropFirst() {
                path.addLine(to: pt)
            }
        }
    }

    private func fillPath(for coords: [CGPoint], height: CGFloat) -> Path {
        Path { path in
            guard let first = coords.first, let last = coords.last else { return }
            let bottomY = max(0, height - 2)
            path.move(to: first)
            for pt in coords.dropFirst() {
                path.addLine(to: pt)
            }
            path.addLine(to: CGPoint(x: last.x, y: bottomY))
            path.addLine(to: CGPoint(x: first.x, y: bottomY))
            path.closeSubpath()
        }
    }
}

struct HomeHistoryCardRow: View, Equatable {
    let row: HomeHistoryRow
    let isPrivacyHidden: Bool
    let colorScheme: ColorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                HStack(spacing: 4) {
                    Text(row.stockName)
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
                    Text(row.stockCode)
                        .font(.system(size: 12, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
                }
                Spacer(minLength: 6)
                Text(isPrivacyHidden ? HomeContent.PrivacyMask.rowProfitAndRate : row.profitAndRate)
                    .font(.system(size: 14, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(profitTextColor)
            }

            HStack {
                Text(row.dateTime)
                Spacer()
                Text("起点 \(row.startMonth)")
            }
            .font(.system(size: 11.5))
            .monospacedDigit()
            .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))

            HStack(spacing: 6) {
                Text("结算资金 \(isPrivacyHidden ? HomeContent.PrivacyMask.rowCapital : row.settledCapital)")
                    .font(.system(size: 11.5))
                    .monospacedDigit()
                    .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
                Spacer(minLength: 6)
                markerChips
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 13)
        .padding(.vertical, 11)
        .overlay(alignment: .leading) {
            RoundedRectangle(cornerRadius: 2)
                .fill(accentBarColor)
                .frame(width: 3.5)
                .padding(.vertical, 10)
        }
        .background {
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .fill(HomeSurfaceTheme.cardBackground(for: colorScheme))
                .shadow(
                    color: colorScheme == .light ? HomeSurfaceTheme.cardShadowColor(for: colorScheme) : .clear,
                    radius: colorScheme == .light ? 6 : 0,
                    x: 0,
                    y: colorScheme == .light ? 2 : 0
                )
        }
        .overlay(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .stroke(HomeSurfaceTheme.hairline(for: colorScheme), lineWidth: 1)
        )
    }

    private var accentBarColor: Color {
        row.sign == .zero
            ? HomeSurfaceTheme.tertiaryText(for: colorScheme)
            : HomeSurfaceTheme.profitSemanticColor(for: row.sign, colorScheme: colorScheme)
    }

    private var profitTextColor: Color {
        isPrivacyHidden
            ? HomeSurfaceTheme.secondaryText(for: colorScheme)
            : HomeSurfaceTheme.profitSemanticColor(for: row.sign, colorScheme: colorScheme)
    }

    private var markerChips: some View {
        HStack(spacing: 5) {
            if row.replayInProgress {
                badge(
                    "再次训练中",
                    fg: HomeSurfaceTheme.accentColor(for: colorScheme),
                    bg: HomeSurfaceTheme.accentSoftBackground(for: colorScheme)
                )
            }
            switch row.reviewMarker {
            case .inProgress:
                badge(
                    "复盘中",
                    fg: HomeSurfaceTheme.reviewProgressColor(for: colorScheme),
                    bg: HomeSurfaceTheme.reviewProgressSoftBackground(for: colorScheme)
                )
            case .saved:
                badge(
                    "已复盘",
                    fg: HomeSurfaceTheme.reviewSavedColor(for: colorScheme),
                    bg: HomeSurfaceTheme.reviewSavedSoftBackground(for: colorScheme)
                )
            case .none:
                EmptyView()
            }
        }
    }

    private func badge(_ title: String, fg: Color, bg: Color) -> some View {
        Text(title)
            .font(.system(size: 10.5, weight: .bold))
            .foregroundStyle(fg)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(bg, in: Capsule())
    }
}

struct HomeBrandMark: View {
    var body: some View {
        let grad = LinearGradient(
            colors: [Color(red: 30 / 255, green: 41 / 255, blue: 59 / 255), Color(red: 15 / 255, green: 23 / 255, blue: 42 / 255)],
            startPoint: .topLeading, endPoint: .bottomTrailing
        )
        return ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(grad)
                .shadow(color: Color.black.opacity(0.18), radius: 5, x: 0, y: 2)
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Color.white.opacity(0.12), lineWidth: 1))
            HStack(spacing: 4) {
                candle(color: Color(red: 242 / 255, green: 73 / 255, blue: 80 / 255), wickH: 14, bodyH: 7)
                candle(color: Color(red: 46 / 255, green: 204 / 255, blue: 113 / 255), wickH: 12, bodyH: 6)
            }
        }
        .frame(width: 34, height: 34)
    }

    private func candle(color: Color, wickH: CGFloat, bodyH: CGFloat) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 1).fill(color).frame(width: 1.7, height: wickH)
            RoundedRectangle(cornerRadius: 1).fill(color).frame(width: 4, height: bodyH)
        }
    }
}
