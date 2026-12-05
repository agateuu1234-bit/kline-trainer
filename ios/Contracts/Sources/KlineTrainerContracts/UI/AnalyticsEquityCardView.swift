// ios/Contracts/Sources/KlineTrainerContracts/UI/AnalyticsEquityCardView.swift
// Spec: docs/superpowers/specs/2026-12-04-performance-analytics-design.md §4.3.4 (Card 1)

import SwiftUI

struct AnalyticsEquityCardView: View {
    let overview: AnalyticsOverviewSummary
    let points: [AnalyticsEquityPoint]
    @Environment(\.colorScheme) private var colorScheme
    @State private var selectedIndex: Int = 0

    private var activePoint: AnalyticsEquityPoint? {
        guard !points.isEmpty else { return nil }
        let safeIndex = min(max(0, selectedIndex), points.count - 1)
        return points[safeIndex]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            heroHeader
            equityChartContainer
            kpiStrip
        }
        .padding(16)
        .analyticsCardSurface(colorScheme: colorScheme)
        .onAppear { resetSelectionToLatest() }
        .onChange(of: overview.range) { _, _ in resetSelectionToLatest() }
        .onChange(of: points.count) { _, _ in resetSelectionToLatest() }
    }

    private func resetSelectionToLatest() {
        selectedIndex = max(0, points.count - 1)
    }

    private var heroHeader: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(overview.heroTitleText)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
                Text(overview.heroPrimaryText)
                    .font(.system(size: 26, weight: .heavy))
                    .monospacedDigit()
                    .foregroundStyle(
                        HomeSurfaceTheme.profitSemanticColor(for: overview.totalProfitSign, colorScheme: colorScheme)
                    )
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            Spacer(minLength: 8)
            returnRatePill
        }
    }

    private var returnRatePill: some View {
        let sign = overview.cumReturnSign
        let arrow: String
        switch sign {
        case .positive: arrow = "↗ "
        case .negative: arrow = "↘ "
        case .zero: arrow = ""
        }
        let fg = sign == .zero
            ? HomeSurfaceTheme.secondaryText(for: colorScheme)
            : HomeSurfaceTheme.profitSemanticColor(for: sign, colorScheme: colorScheme)
        let bg = HomeSurfaceTheme.profitPillBackground(for: sign, colorScheme: colorScheme)

        return Text("\(arrow)\(overview.cumReturnRateText)")
            .font(.system(size: 11.5, weight: .bold))
            .monospacedDigit()
            .foregroundStyle(fg)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(bg, in: Capsule())
    }

    private var equityChartContainer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if points.isEmpty {
                Text("净值折线因历史单局数值异常已略过，累计盈亏仍按当前活跃期真实余额对账")
                    .font(.system(size: 11.5))
                    .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
                    .frame(maxWidth: .infinity, minHeight: 72, alignment: .center)
                    .multilineTextAlignment(.center)
            } else {
                if let point = activePoint {
                    selectedPointCallout(point)
                }
                EquityCurveCanvas(
                    points: points,
                    baselineY: overview.baselineNormalizedY,
                    trendSign: overview.totalProfitSign,
                    selectedIndex: min(max(0, selectedIndex), max(0, points.count - 1)),
                    onSelectIndex: { selectedIndex = $0 }
                )
                .frame(height: 128)
                if overview.hasResetGapInCurve {
                    Text("含旧版重置断点，资金线按断点分段显示；顶部为各局交易盈亏之和")
                        .font(.system(size: 10.5))
                        .foregroundStyle(HomeSurfaceTheme.tertiaryText(for: colorScheme))
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            HomeSurfaceTheme.mutedBackground(for: colorScheme).opacity(colorScheme == .dark ? 0.55 : 0.45),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
    }

    private func selectedPointCallout(_ point: AnalyticsEquityPoint) -> some View {
        HStack(spacing: 8) {
            Text(point.stockLabel)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
                .lineLimit(1)
            Spacer(minLength: 4)
            HStack(spacing: 5) {
                Text(point.settledCapitalText)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
                Text(point.sessionProfitText)
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(
                        HomeSurfaceTheme.profitSemanticColor(for: point.profitSign, colorScheme: colorScheme)
                    )
            }
            .monospacedDigit()
        }
    }

    private var kpiStrip: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(HomeSurfaceTheme.hairline(for: colorScheme))
                .frame(height: 1)
                .padding(.bottom, 11)
            HStack(spacing: 0) {
                kpiCell(
                    label: "胜率",
                    value: overview.winRateText,
                    valueColor: overview.winRateIsPositive
                        ? HomeSurfaceTheme.profitColor(for: colorScheme)
                        : HomeSurfaceTheme.lossColor(for: colorScheme)
                )
                kpiDivider
                kpiCell(
                    label: "盈亏比",
                    value: overview.profitFactorText,
                    valueColor: HomeSurfaceTheme.primaryText(for: colorScheme)
                )
                kpiDivider
                kpiCell(
                    label: overview.thirdKPILabel,
                    value: overview.expectancyText,
                    valueColor: HomeSurfaceTheme.profitSemanticColor(
                        for: overview.expectancySign,
                        colorScheme: colorScheme
                    )
                )
            }
        }
    }

    private func kpiCell(label: String, value: String, valueColor: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
            Text(value)
                .font(.system(size: 15, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(valueColor)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 6)
    }

    private var kpiDivider: some View {
        Rectangle()
            .fill(HomeSurfaceTheme.hairline(for: colorScheme))
            .frame(width: 1, height: 28)
    }
}

private struct EquityCurveCanvas: View {
    let points: [AnalyticsEquityPoint]
    let baselineY: Double
    let trendSign: ProfitSign
    let selectedIndex: Int
    let onSelectIndex: (Int) -> Void
    @Environment(\.colorScheme) private var colorScheme

    private var strokeColor: Color {
        switch trendSign {
        case .positive: return HomeSurfaceTheme.profitColor(for: colorScheme)
        case .negative: return HomeSurfaceTheme.lossColor(for: colorScheme)
        case .zero: return HomeSurfaceTheme.secondaryText(for: colorScheme)
        }
    }

    var body: some View {
        GeometryReader { proxy in
            Canvas { context, size in
                drawChart(in: &context, size: size)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        selectNearestPoint(atX: value.location.x, width: proxy.size.width)
                    }
            )
        }
    }

    private func selectNearestPoint(atX tapX: CGFloat, width: CGFloat) {
        guard points.count > 1, width > 0 else {
            if !points.isEmpty { onSelectIndex(0) }
            return
        }
        let padX: CGFloat = 8
        let usableW = max(1, width - padX * 2)
        let normX = min(1, max(0, (tapX - padX) / usableW))
        let nearest = Int((normX * CGFloat(points.count - 1)).rounded())
        onSelectIndex(min(max(0, nearest), points.count - 1))
    }

    private func drawChart(in context: inout GraphicsContext, size: CGSize) {
        let padX: CGFloat = 8
        let padY: CGFloat = 10
        let usableW = max(1, size.width - padX * 2)
        let usableH = max(1, size.height - padY * 2)

        let baseCanvasY = (size.height - padY) - CGFloat(min(1, max(0, baselineY))) * usableH
        var dashPath = Path()
        dashPath.move(to: CGPoint(x: padX, y: baseCanvasY))
        dashPath.addLine(to: CGPoint(x: size.width - padX, y: baseCanvasY))
        context.stroke(
            dashPath,
            with: .color(HomeSurfaceTheme.tertiaryText(for: colorScheme).opacity(0.45)),
            style: StrokeStyle(lineWidth: 1, dash: [4, 4])
        )

        let coords = points.map { pt in
            CGPoint(
                x: padX + CGFloat(pt.x) * usableW,
                y: (size.height - padY) - CGFloat(pt.y) * usableH
            )
        }
        guard !coords.isEmpty else { return }

        if coords.count >= 2 {
            drawAreaAndLine(coords: coords, size: size, in: &context)
        }
        drawDots(coords: coords, in: &context)
    }

    private func drawAreaAndLine(coords: [CGPoint], size: CGSize, in context: inout GraphicsContext) {
        var segments: [[CGPoint]] = []
        var gapPositions: [CGFloat] = []
        for (idx, pt) in coords.enumerated() {
            if idx == 0 {
                segments.append([pt])
            } else if idx < points.count, points[idx].hasDiscontinuityBefore {
                gapPositions.append((coords[idx - 1].x + pt.x) * 0.5)
                segments.append([pt])
            } else {
                segments[segments.count - 1].append(pt)
            }
        }
        for gapX in gapPositions {
            var sep = Path()
            sep.move(to: CGPoint(x: gapX, y: 4))
            sep.addLine(to: CGPoint(x: gapX, y: size.height - 4))
            context.stroke(
                sep,
                with: .color(HomeSurfaceTheme.tertiaryText(for: colorScheme).opacity(0.65)),
                style: StrokeStyle(lineWidth: 1, dash: [3, 3])
            )
        }
        for segment in segments {
            guard segment.count >= 2, let first = segment.first, let last = segment.last else { continue }
            var area = Path()
            area.move(to: first)
            for pt in segment.dropFirst() { area.addLine(to: pt) }
            area.addLine(to: CGPoint(x: last.x, y: size.height - 2))
            area.addLine(to: CGPoint(x: first.x, y: size.height - 2))
            area.closeSubpath()
            context.fill(
                area,
                with: .linearGradient(
                    Gradient(colors: [strokeColor.opacity(0.26), strokeColor.opacity(0.0)]),
                    startPoint: .zero,
                    endPoint: CGPoint(x: 0, y: size.height)
                )
            )
            var line = Path()
            line.move(to: first)
            for pt in segment.dropFirst() { line.addLine(to: pt) }
            context.stroke(
                line,
                with: .color(strokeColor),
                style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round)
            )
        }
    }

    private func drawDots(coords: [CGPoint], in context: inout GraphicsContext) {
        let cardBg = HomeSurfaceTheme.cardBackground(for: colorScheme)
        for (idx, pt) in coords.enumerated() {
            let isActive = idx == selectedIndex
            let radius: CGFloat = isActive ? 5.0 : 2.6
            if isActive {
                let halo = CGRect(x: pt.x - 8, y: pt.y - 8, width: 16, height: 16)
                context.fill(Path(ellipseIn: halo), with: .color(strokeColor.opacity(0.22)))
                let ring = CGRect(x: pt.x - 6, y: pt.y - 6, width: 12, height: 12)
                context.fill(Path(ellipseIn: ring), with: .color(cardBg))
            }
            let dot = CGRect(x: pt.x - radius, y: pt.y - radius, width: radius * 2, height: radius * 2)
            context.fill(Path(ellipseIn: dot), with: .color(strokeColor))
        }
    }
}
