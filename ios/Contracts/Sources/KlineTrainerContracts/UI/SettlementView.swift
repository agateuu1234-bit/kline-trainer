// ios/Contracts/Sources/KlineTrainerContracts/UI/SettlementView.swift
// 本局结算页（跨 iOS / macOS / Mac Catalyst 原生 SwiftUI，禁用 #if canImport(UIKit)）。
// 仅消费 SettlementContent 纯值层与外部传入的 onConfirm 回调，保持原有 init 签名不变。

import SwiftUI

public struct SettlementView: View {
    private let content: SettlementContent
    private let onConfirm: () -> Void

    @State private var availableWidth: CGFloat = 0
    @Environment(\.colorScheme) private var colorScheme

    public init(record: TrainingRecord, onConfirm: @escaping () -> Void) {
        self.content = SettlementContent(record: record)
        self.onConfirm = onConfirm
    }

    public var body: some View {
        let t = SettlementTheme.forScheme(colorScheme == .dark)
        let layoutMode = SettlementLayoutMetrics.mode(forWidth: availableWidth)
        VStack(spacing: 0) {
            headerBar(theme: t)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 12) {
                    if let notice = content.replayNoticeText {
                        replayNoticeBanner(notice, theme: t)
                    }
                    adaptiveSections(layoutMode: layoutMode, theme: t)
                }
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .padding(.bottom, 16)
                .frame(maxWidth: 960)
                .frame(maxWidth: .infinity)
            }
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.width
            } action: { newWidth in
                availableWidth = newWidth
            }

            footerBar(theme: t, confirmMaxWidth: SettlementLayoutMetrics.confirmButtonMaxWidth(forWidth: availableWidth))
        }
        .background(t.sheetBg.ignoresSafeArea())
    }

    // MARK: - 顶部标题行

    private func headerBar(theme t: SettlementTheme) -> some View {
        HStack(spacing: 8) {
            Text("本局结算")
                .font(.system(size: 20, weight: .heavy))
                .tracking(-0.4)
                .foregroundStyle(t.textPrimary)

            Text(content.modeBadgeText)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(content.isReplay ? t.indigo : t.accent)
                .padding(.horizontal, 9)
                .padding(.vertical, 3)
                .background(Capsule().fill(content.isReplay ? t.indigoSoft : t.accentSoft))

            Spacer(minLength: 8)

            Text(content.startMonth)
                .font(.system(size: 11.5, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(t.textSecondary)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(t.mutedBg))
        }
        .padding(.horizontal, 18)
        .padding(.top, 14)
        .padding(.bottom, 10)
    }

    // MARK: - Replay 提示横幅

    private func replayNoticeBanner(_ text: String, theme t: SettlementTheme) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "info.circle").font(.system(size: 15, weight: .semibold))
            Text(text).font(.system(size: 12, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(t.indigo)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(t.indigoSoft)
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(t.indigoBorder, lineWidth: 1))
        )
    }

    // MARK: - Hero 盲测揭晓与盈亏主卡

    func heroCard(theme t: SettlementTheme) -> some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(t.directionColor(content.profitDirection, flat: t.textTertiary))
                .frame(height: 3.5)

            VStack(alignment: .leading, spacing: 12) {
                heroRevealHeader(theme: t)
                Divider().overlay(t.hairline)
                heroProfitBlock(theme: t)
                DashedDivider()
                    .stroke(t.hairlineStrong, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    .frame(height: 1)
                heroCapitalRow(theme: t)
            }
            .padding(16)
        }
        .background(t.cardBg)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(t.hairline, lineWidth: 1))
        .shadow(color: t.cardShadow, radius: 10, x: 0, y: 4)
    }

    private func heroRevealHeader(theme t: SettlementTheme) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Image(systemName: "eye").font(.system(size: 11, weight: .bold))
                    Text("本局标的与起始周期已揭晓").font(.system(size: 11, weight: .bold)).tracking(0.2)
                }
                .foregroundStyle(t.accent)

                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(content.stockName)
                        .font(.system(size: 18, weight: .heavy))
                        .tracking(-0.3)
                        .foregroundStyle(t.textPrimary)
                    Text(content.stockCode)
                        .font(.system(size: 13, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(t.textSecondary)
                }
            }

            Spacer(minLength: 8)

            Text(content.outcomeText)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(t.directionColor(content.profitDirection, flat: t.textSecondary))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(t.directionSoft(content.profitDirection)))
        }
    }

    private func heroProfitBlock(theme t: SettlementTheme) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("本局盈亏金额")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(t.textSecondary)

            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(content.profitAmount)
                    .font(.system(size: 32, weight: .heavy))
                    .monospacedDigit()
                    .tracking(-0.8)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .foregroundStyle(t.directionColor(content.profitDirection, flat: t.textPrimary))

                Spacer(minLength: 6)

                HStack(spacing: 4) {
                    Image(systemName: trendSymbolName(for: content.returnRateDirection))
                        .font(.system(size: 11, weight: .bold))
                    Text(content.returnRate)
                        .font(.system(size: 12.5, weight: .bold))
                        .monospacedDigit()
                }
                .foregroundStyle(t.directionColor(content.returnRateDirection, flat: t.textSecondary))
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Capsule().fill(t.directionSoft(content.returnRateDirection)))
            }
        }
    }

    private func heroCapitalRow(theme t: SettlementTheme) -> some View {
        HStack {
            Text(content.capitalLabel).font(.system(size: 12.5, weight: .medium)).foregroundStyle(t.textSecondary)
            Spacer()
            Text(content.totalCapital).font(.system(size: 13, weight: .bold)).monospacedDigit().foregroundStyle(t.textPrimary)
        }
    }

    // MARK: - 2x2 KPI 指标网格

    func kpiGrid(theme t: SettlementTheme) -> some View {
        let columns = [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]
        return LazyVGrid(columns: columns, spacing: 10) {
            kpiCard(KpiMetric(title: "总收益率", dotColor: t.accent, value: content.returnRate,
                              valueColor: t.directionColor(content.returnRateDirection, flat: t.textPrimary),
                              subtitle: content.returnRateSubtitle), theme: t)
            drawdownKpiCard(theme: t)
            kpiCard(KpiMetric(title: "买入次数", dotColor: t.profit, value: content.buyCount,
                              valueColor: t.textPrimary, subtitle: content.buyCountSubtitle), theme: t)
            kpiCard(KpiMetric(title: "卖出次数", dotColor: t.loss, value: content.sellCount,
                              valueColor: t.textPrimary, subtitle: content.sellCountSubtitle), theme: t)
        }
    }

    private func kpiCard(_ metric: KpiMetric, theme t: SettlementTheme) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            kpiHeader(title: metric.title, dotColor: metric.dotColor, theme: t)
            Text(metric.value)
                .font(.system(size: 20, weight: .heavy))
                .monospacedDigit()
                .tracking(-0.3)
                .foregroundStyle(metric.valueColor)
            Text(metric.subtitle)
                .font(.system(size: 11))
                .foregroundStyle(t.textTertiary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.horizontal, 13)
        .padding(.vertical, 12)
        .settlementCardSurface(cornerRadius: 16, theme: t)
    }

    private func drawdownKpiCard(theme t: SettlementTheme) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            kpiHeader(title: "最大回撤", dotColor: t.warn, theme: t)
            Text(content.maxDrawdown)
                .font(.system(size: 20, weight: .heavy))
                .monospacedDigit()
                .tracking(-0.3)
                .foregroundStyle(t.textPrimary)

            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(t.mutedBg)
                    Capsule()
                        .fill(drawdownBarColor(theme: t))
                        .frame(width: max(0, proxy.size.width * max(0.04, content.drawdownBarProgress)))
                }
            }
            .frame(height: 4)
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.horizontal, 13)
        .padding(.vertical, 12)
        .settlementCardSurface(cornerRadius: 16, theme: t)
    }

    private func kpiHeader(title: String, dotColor: Color, theme t: SettlementTheme) -> some View {
        HStack {
            Text(title).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(t.textSecondary)
            Spacer()
            Circle().fill(dotColor).frame(width: 7, height: 7)
        }
    }

    // MARK: - 本局执行口径（InsetGrouped）

    func executionBasisSection(theme t: SettlementTheme) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("本局执行口径")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(t.textSecondary)
                .padding(.horizontal, 4)

            VStack(spacing: 0) {
                HStack {
                    Text("推进进度").font(.system(size: 13, weight: .medium)).foregroundStyle(t.textSecondary)
                    Spacer()
                    Text(content.progressText).font(.system(size: 13, weight: .semibold)).monospacedDigit().foregroundStyle(t.textPrimary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)

                Divider().overlay(t.hairline)

                HStack {
                    Text("适用佣金").font(.system(size: 13, weight: .medium)).foregroundStyle(t.textSecondary)
                    Spacer()
                    HStack(spacing: 6) {
                        Text(content.commissionRateText)
                            .font(.system(size: 13, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(t.textPrimary)
                        Text(content.minCommissionBadgeText)
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(content.isMinCommissionExempt ? t.accent : t.textSecondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(content.isMinCommissionExempt ? t.accentSoft : t.mutedBg)
                            )
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
            }
            .settlementCardSurface(cornerRadius: 16, theme: t)
        }
    }

    // MARK: - 底部固定毛玻璃操作栏

    private func footerBar(theme t: SettlementTheme, confirmMaxWidth: CGFloat? = nil) -> some View {
        VStack(spacing: 0) {
            Rectangle().fill(t.hairline).frame(height: 1)

            Button(action: onConfirm) {
                Text("确认")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(
                        RoundedRectangle(cornerRadius: 15, style: .continuous)
                            .fill(LinearGradient(colors: [t.accent, t.accentEnd], startPoint: .topLeading, endPoint: .bottomTrailing))
                    )
                    .shadow(color: t.accent.opacity(0.25), radius: 10, x: 0, y: 6)
            }
            .buttonStyle(.plain)
            .frame(maxWidth: confirmMaxWidth ?? .infinity)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 16)
        }
        .background(.ultraThinMaterial)
    }

    private func trendSymbolName(for direction: SettlementContent.Direction) -> String {
        switch direction {
        case .profit: return "chart.line.uptrend.xyaxis"
        case .loss:   return "chart.line.downtrend.xyaxis"
        case .flat:   return "minus"
        }
    }

    private func drawdownBarColor(theme t: SettlementTheme) -> Color {
        switch content.drawdownRiskLevel {
        case .low:    return t.textTertiary
        case .normal: return t.loss
        case .high:   return t.warn
        }
    }
}

// MARK: - 私有模型、主题与形状辅助（跨平台 SwiftUI，消费 AppPalette）

private struct KpiMetric {
    let title: String
    let dotColor: Color
    let value: String
    let valueColor: Color
    let subtitle: String
}

struct SettlementTheme {
    let sheetBg, cardBg, mutedBg, hairline, hairlineStrong: Color
    let textPrimary, textSecondary, textTertiary: Color
    let profit, profitSoft, loss, lossSoft, neutralSoft: Color
    let accent, accentEnd, accentSoft, warn, indigo, indigoSoft, indigoBorder, cardShadow: Color

    static let light = SettlementTheme(
        sheetBg: srgb(0.949, 0.953, 0.969), cardBg: .white, mutedBg: srgb(0.914, 0.925, 0.949),
        hairline: srgb(0.059, 0.090, 0.165, 0.08), hairlineStrong: srgb(0.059, 0.090, 0.165, 0.14),
        textPrimary: srgb(0.067, 0.094, 0.153), textSecondary: srgb(0.420, 0.447, 0.502),
        textTertiary: srgb(0.612, 0.639, 0.686),
        profit: rgba(AppPalette.light.profitRed), profitSoft: rgba(AppPalette.light.profitRed).opacity(0.10),
        loss: rgba(AppPalette.light.lossGreen), lossSoft: rgba(AppPalette.light.lossGreen).opacity(0.10),
        neutralSoft: srgb(0.420, 0.447, 0.502, 0.12),
        accent: srgb(0.145, 0.388, 0.922), accentEnd: srgb(0.114, 0.306, 0.847),
        accentSoft: srgb(0.145, 0.388, 0.922, 0.12), warn: srgb(0.851, 0.467, 0.024),
        indigo: srgb(0.310, 0.275, 0.898), indigoSoft: srgb(0.310, 0.275, 0.898, 0.10),
        indigoBorder: srgb(0.310, 0.275, 0.898, 0.20), cardShadow: srgb(0.059, 0.090, 0.165, 0.05)
    )

    static let dark = SettlementTheme(
        sheetBg: srgb(0.067, 0.075, 0.094), cardBg: srgb(0.086, 0.094, 0.122), mutedBg: srgb(0.137, 0.153, 0.204),
        hairline: Color.white.opacity(0.08), hairlineStrong: Color.white.opacity(0.15),
        textPrimary: srgb(0.953, 0.957, 0.965), textSecondary: srgb(0.612, 0.639, 0.686),
        textTertiary: srgb(0.420, 0.447, 0.502),
        profit: rgba(AppPalette.dark.profitRed), profitSoft: rgba(AppPalette.dark.profitRed).opacity(0.16),
        loss: rgba(AppPalette.dark.lossGreen), lossSoft: rgba(AppPalette.dark.lossGreen).opacity(0.16),
        neutralSoft: srgb(0.612, 0.639, 0.686, 0.16),
        accent: srgb(0.231, 0.510, 0.965), accentEnd: srgb(0.145, 0.388, 0.922),
        accentSoft: srgb(0.231, 0.510, 0.965, 0.18), warn: srgb(0.961, 0.620, 0.043),
        indigo: srgb(0.506, 0.549, 0.973), indigoSoft: srgb(0.506, 0.549, 0.973, 0.16),
        indigoBorder: srgb(0.506, 0.549, 0.973, 0.24), cardShadow: Color.black.opacity(0.35)
    )

    static func forScheme(_ isDark: Bool) -> SettlementTheme { isDark ? .dark : .light }

    private static func rgba(_ c: AppColorRGBA) -> Color {
        Color(.sRGB, red: c.red, green: c.green, blue: c.blue, opacity: c.alpha)
    }

    private static func srgb(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> Color {
        Color(.sRGB, red: r, green: g, blue: b, opacity: a)
    }

    func directionColor(_ direction: SettlementContent.Direction, flat: Color) -> Color {
        switch direction {
        case .profit: return profit
        case .loss:   return loss
        case .flat:   return flat
        }
    }

    func directionSoft(_ direction: SettlementContent.Direction) -> Color {
        switch direction {
        case .profit: return profitSoft
        case .loss:   return lossSoft
        case .flat:   return neutralSoft
        }
    }
}

private extension View {
    func settlementCardSurface(cornerRadius: CGFloat, theme t: SettlementTheme) -> some View {
        self
            .background(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).fill(t.cardBg))
            .overlay(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).stroke(t.hairline, lineWidth: 1))
            .shadow(color: t.cardShadow, radius: 8, x: 0, y: 2)
    }
}

private struct DashedDivider: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        return path
    }
}

// MARK: - DEBUG-only preview fixtures (fileprivate 防跨模块污染)

#if DEBUG
fileprivate extension TrainingRecord {
    static func preview() -> TrainingRecord {
        TrainingRecord(
            id: 1, trainingSetFilename: "preview.sqlite", createdAt: 1_700_000_000,
            stockCode: "600519", stockName: "贵州茅台", startYear: 2021, startMonth: 8,
            totalCapital: 1_000_000, profit: 142_850, returnRate: 0.1429, maxDrawdown: -0.0462,
            buyCount: 6, sellCount: 5,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true), finalTick: 120
        )
    }

    static func previewLoss() -> TrainingRecord {
        TrainingRecord(
            id: 2, trainingSetFilename: "preview.sqlite", createdAt: 1_700_000_100,
            stockCode: "300750", stockName: "宁德时代", startYear: 2022, startMonth: 11,
            totalCapital: 1_000_000, profit: -68_420.50, returnRate: -0.0684, maxDrawdown: -0.1185,
            buyCount: 4, sellCount: 4,
            feeSnapshot: FeeSnapshot(commissionRate: 0.00015, minCommissionEnabled: false), finalTick: 120
        )
    }

    static func previewFlat() -> TrainingRecord {
        TrainingRecord(
            id: 3, trainingSetFilename: "preview.sqlite", createdAt: 1_700_000_200,
            stockCode: "600036", stockName: "招商银行", startYear: 2023, startMonth: 4,
            totalCapital: 1_000_000, profit: 0, returnRate: 0, maxDrawdown: 0,
            buyCount: 0, sellCount: 0,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true), finalTick: 120
        )
    }

    static func previewReplay() -> TrainingRecord {
        TrainingRecord(
            id: nil, trainingSetFilename: "preview.sqlite", createdAt: 1_700_000_300,
            stockCode: "002594", stockName: "比亚迪", startYear: 2020, startMonth: 6,
            totalCapital: 1_000_000, profit: 95_240, returnRate: 0.0952, maxDrawdown: -0.0318,
            buyCount: 5, sellCount: 4,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: false), finalTick: 120
        )
    }
}

#Preview("盈利结算") { SettlementView(record: .preview(), onConfirm: {}) }
#Preview("亏损结算") { SettlementView(record: .previewLoss(), onConfirm: {}) }
#Preview("持平观望") { SettlementView(record: .previewFlat(), onConfirm: {}) }
#Preview("再次训练 Replay") { SettlementView(record: .previewReplay(), onConfirm: {}) }
#endif
