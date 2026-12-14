// ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsChartStyleView.swift
// WP-A1 / WP-A1b：全局「K 线形态」设置页、主/副图联动实时预览与平台无关辅助模型。

import Foundation
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// MARK: - 平台无关纯内容与主/副图联动预览数据

public enum SettingsChartStyleContent {
    public static let pageTitle = "K 线形态"
    public static let entryTitle = "K 线形态"
    public static let mainSectionTabTitle = "主图形态"
    public static let subChartSectionTitle = "副图柱图形态"
    public static let heikinAshiNote =
        "仅切换主图视觉形态；平均 K 线模式下技术指标、画线吸附、十字光标读数与撮合价格仍严格使用真实 K 线价格。"

    public struct LinkedPreviewData: Equatable, Sendable {
        public let candles: ArraySlice<KLineCandle>
        public let mainViewport: ChartViewport
        public let mainFrame: CGRect
        public let volumeSlot: SubChartRenderData
        public let macdSlot: SubChartRenderData
    }

    public static func groupHeader(for group: CandleGlyphGroup) -> String {
        group.title
    }

    public static func styles(in group: CandleGlyphGroup) -> [CandleGlyphStyle] {
        group.styles
    }

    public static func summarySubtitle(for style: CandleGlyphStyle) -> String {
        style.displayName
    }

    public static func summarySubtitle(
        candleStyle: CandleGlyphStyle,
        subChartStyle: SubChartBarStyle
    ) -> String {
        "\(candleStyle.displayName) · \(subChartStyle.displayName)"
    }

    private struct PreviewBarSpec {
        let o, h, l, c: Double
        let v: Int64
    }

    /// 供设置页实时预览使用的确定性 28 根样例 K 线（涵盖阳线、阴线、平盘十字与成交量波动）。
    public static let previewSampleCandles: [KLineCandle] = {
        let specs: [PreviewBarSpec] = [
            PreviewBarSpec(o: 10.20, h: 10.52, l: 10.12, c: 10.45, v: 1800),
            PreviewBarSpec(o: 10.45, h: 10.68, l: 10.35, c: 10.58, v: 2200),
            PreviewBarSpec(o: 10.58, h: 10.64, l: 10.22, c: 10.28, v: 1650),
            PreviewBarSpec(o: 10.28, h: 10.40, l: 10.15, c: 10.28, v: 980),   // 十字平盘
            PreviewBarSpec(o: 10.28, h: 10.75, l: 10.25, c: 10.70, v: 2900),
            PreviewBarSpec(o: 10.70, h: 11.08, l: 10.64, c: 10.96, v: 3600),
            PreviewBarSpec(o: 10.96, h: 11.12, l: 10.72, c: 10.80, v: 2100),
            PreviewBarSpec(o: 10.80, h: 10.88, l: 10.42, c: 10.50, v: 1950),
            PreviewBarSpec(o: 10.50, h: 10.62, l: 10.36, c: 10.55, v: 1300),
            PreviewBarSpec(o: 10.55, h: 10.98, l: 10.50, c: 10.92, v: 3100),
            PreviewBarSpec(o: 10.92, h: 11.35, l: 10.86, c: 11.24, v: 4200),
            PreviewBarSpec(o: 11.24, h: 11.46, l: 11.10, c: 11.18, v: 2400),
            PreviewBarSpec(o: 11.18, h: 11.25, l: 10.88, c: 10.94, v: 1750),
            PreviewBarSpec(o: 10.94, h: 11.02, l: 10.70, c: 10.74, v: 1450),
            PreviewBarSpec(o: 10.74, h: 10.74, l: 10.74, c: 10.74, v: 620),   // 一字平盘
            PreviewBarSpec(o: 10.74, h: 11.10, l: 10.72, c: 11.05, v: 3400),
            PreviewBarSpec(o: 11.05, h: 11.48, l: 11.00, c: 11.42, v: 4600),
            PreviewBarSpec(o: 11.42, h: 11.65, l: 11.28, c: 11.34, v: 2750),
            PreviewBarSpec(o: 11.34, h: 11.52, l: 11.15, c: 11.48, v: 3200),
            PreviewBarSpec(o: 11.48, h: 11.88, l: 11.40, c: 11.80, v: 4900),
            PreviewBarSpec(o: 11.80, h: 11.92, l: 11.45, c: 11.52, v: 2600),
            PreviewBarSpec(o: 11.52, h: 11.62, l: 11.18, c: 11.26, v: 2250),
            PreviewBarSpec(o: 11.26, h: 11.42, l: 11.12, c: 11.38, v: 1900),
            PreviewBarSpec(o: 11.38, h: 11.74, l: 11.34, c: 11.68, v: 3750),
            PreviewBarSpec(o: 11.68, h: 11.96, l: 11.60, c: 11.88, v: 4100),
            PreviewBarSpec(o: 11.88, h: 11.98, l: 11.62, c: 11.70, v: 2300),
            PreviewBarSpec(o: 11.70, h: 11.82, l: 11.44, c: 11.50, v: 1850),
            PreviewBarSpec(o: 11.50, h: 11.90, l: 11.48, c: 11.84, v: 3550)
        ]
        return specs.enumerated().map { idx, item in
            KLineCandle(
                period: .daily,
                datetime: Int64(1_772_323_200 + idx * 86_400),
                open: item.o,
                high: item.h,
                low: item.l,
                close: item.c,
                volume: item.v,
                amount: nil,
                ma66: nil,
                bollUpper: nil,
                bollMid: nil,
                bollLower: nil,
                macdDiff: nil,
                macdDea: nil,
                macdBar: nil,
                globalIndex: idx,
                endGlobalIndex: idx
            )
        }
    }()

    /// 生成主图预览画布使用的几何与序列快照（`heikinAshi` 仅切换渲染序列）。
    public static func previewRenderInput(
        for style: CandleGlyphStyle,
        size: CGSize
    ) -> (candles: ArraySlice<KLineCandle>, viewport: ChartViewport) {
        let base = previewSampleCandles
        let slice = style == .heikinAshi ? HeikinAshiTransform.candles(from: base)[...] : base[...]
        let insetFrame = CGRect(x: 8, y: 8, width: max(1, size.width - 16), height: max(1, size.height - 16))
        let viewport = makeCoaxialViewport(candles: slice, frame: insetFrame)
        return (slice, viewport)
    }

    /// 生成同轴联动预览数据（主图 + VOL + MACD，严格共享同一水平槽位与中心 X）。
    public static func linkedPreviewData(
        candleStyle: CandleGlyphStyle,
        size: CGSize
    ) -> LinkedPreviewData {
        let base = previewSampleCandles
        let slice = candleStyle == .heikinAshi ? HeikinAshiTransform.candles(from: base)[...] : base[...]
        let padX: CGFloat = 10
        let padY: CGFloat = 8
        let gap: CGFloat = 8
        let availW = max(1, size.width - padX * 2)
        let availH = max(12, size.height - padY * 2 - gap * 2)
        let mainH = (availH * 0.56).rounded(.down)
        let volH = (availH * 0.19).rounded(.down)
        let macdH = max(4, availH - mainH - volH)

        let mainFrame = CGRect(x: padX, y: padY, width: availW, height: mainH)
        let volFrame = CGRect(x: padX, y: mainFrame.maxY + gap, width: availW, height: volH)
        let macdFrame = CGRect(x: padX, y: volFrame.maxY + gap, width: availW, height: macdH)
        let mainViewport = makeCoaxialViewport(candles: slice, frame: mainFrame)

        let volumeSlot = buildPreviewVolumeSlot(base: base, frame: volFrame, viewport: mainViewport)
        let macdSlot = buildPreviewMacdSlot(base: base, frame: macdFrame, viewport: mainViewport)
        return LinkedPreviewData(
            candles: slice,
            mainViewport: mainViewport,
            mainFrame: mainFrame,
            volumeSlot: volumeSlot,
            macdSlot: macdSlot
        )
    }

    private static func makeCoaxialViewport(
        candles: ArraySlice<KLineCandle>,
        frame: CGRect
    ) -> ChartViewport {
        let count = candles.count
        let slotWidth = count > 0 ? frame.width / CGFloat(count) : 8
        let geometry = ChartGeometry(
            candleStep: slotWidth,
            candleWidth: max(2, slotWidth * 0.68),
            gap: max(0.5, slotWidth * 0.32)
        )
        return ChartViewport(
            startIndex: 0,
            visibleCount: count,
            pixelShift: frame.minX + slotWidth * 0.5,
            geometry: geometry,
            priceRange: PriceRange.calculate(from: candles),
            mainChartFrame: frame
        )
    }

    private static func buildPreviewVolumeSlot(
        base: [KLineCandle],
        frame: CGRect,
        viewport: ChartViewport
    ) -> SubChartRenderData {
        let maxVol = max(1.0, base.map { Double($0.volume) }.max() ?? 1.0) * 1.08
        let range = NonDegenerateRange.make(values: [], fallback: 0.0...maxVol)
        let mapper = IndicatorMapper(
            frame: frame, valueRange: range, geometry: viewport.geometry, viewport: viewport, displayScale: 2.0
        )
        let bars: [SubChartBarItem] = base.indices.map { idx in
            let c = base[idx]
            let v = Double(c.volume)
            let cx = mapper.indexToX(idx)
            let top = mapper.valueToY(v)
            let height = max(1.0, frame.maxY - top)
            let slot = snappedSlot(index: idx, viewport: viewport)
            let candleW = viewport.geometry.candleWidth
            return SubChartBarItem(
                rect: CGRect(x: cx - candleW * 0.5, y: frame.maxY - height, width: candleW, height: height),
                colorRole: c.close >= c.open ? .candleUp : .candleDown,
                slotMinX: slot.minX,
                slotMaxX: slot.maxX,
                numericValue: v,
                barIndex: idx
            )
        }
        return SubChartRenderData(
            slotIndex: 0,
            type: .vol,
            frame: frame,
            plotFrame: frame,
            valueRange: range,
            zeroLineY: nil,
            referenceLines: [],
            bars: bars,
            polylines: [],
            axisLabels: []
        )
    }

    private static func buildPreviewMacdSlot(
        base: [KLineCandle],
        frame: CGRect,
        viewport: ChartViewport
    ) -> SubChartRenderData {
        let series = computePreviewMACD(closes: base.map(\.close))
        let allVals = series.dif + series.dea + series.bar + [0.0]
        let range = NonDegenerateRange.make(values: allVals, fallback: -0.5...0.5, paddingRatio: 0.1)
        let mapper = IndicatorMapper(
            frame: frame, valueRange: range, geometry: viewport.geometry, viewport: viewport, displayScale: 2.0
        )
        let zeroY = mapper.valueToY(0)
        let bars: [SubChartBarItem] = base.indices.map { idx in
            let v = series.bar[idx]
            let cx = mapper.indexToX(idx)
            let yVal = mapper.valueToY(v)
            let height = max(1.0, abs(yVal - zeroY))
            let y = v >= 0 ? min(yVal, zeroY - height) : zeroY
            let slot = snappedSlot(index: idx, viewport: viewport)
            return SubChartBarItem(
                rect: CGRect(x: cx - viewport.geometry.candleWidth * 0.5, y: y, width: viewport.geometry.candleWidth, height: height),
                colorRole: v >= 0 ? .macdBarPositive : .macdBarNegative,
                slotMinX: slot.minX,
                slotMaxX: slot.maxX,
                numericValue: v,
                barIndex: idx
            )
        }
        let difPts = base.indices.map { CGPoint(x: mapper.indexToX($0), y: mapper.valueToY(series.dif[$0])) }
        let deaPts = base.indices.map { CGPoint(x: mapper.indexToX($0), y: mapper.valueToY(series.dea[$0])) }
        let polylines = [
            SubChartPolyline(colorRole: .macdDIF, segments: difPts.count >= 2 ? [difPts] : [], lineWidth: 1.3),
            SubChartPolyline(colorRole: .macdDEA, segments: deaPts.count >= 2 ? [deaPts] : [], lineWidth: 1.3)
        ]
        return SubChartRenderData(
            slotIndex: 1,
            type: .macd,
            frame: frame,
            plotFrame: frame,
            valueRange: range,
            zeroLineY: zeroY,
            referenceLines: [],
            bars: bars,
            polylines: polylines,
            axisLabels: []
        )
    }

    private static func computePreviewMACD(closes: [Double]) -> (dif: [Double], dea: [Double], bar: [Double]) {
        guard let first = closes.first else { return ([], [], []) }
        var ema12 = first
        var ema26 = first
        var dea = 0.0
        let k12 = 2.0 / 13.0
        let k26 = 2.0 / 27.0
        let k9 = 2.0 / 10.0
        var difArr: [Double] = []
        var deaArr: [Double] = []
        var barArr: [Double] = []
        for idx in closes.indices {
            let c = closes[idx]
            ema12 = idx == 0 ? c : c * k12 + ema12 * (1.0 - k12)
            ema26 = idx == 0 ? c : c * k26 + ema26 * (1.0 - k26)
            let dif = ema12 - ema26
            dea = idx == 0 ? dif : dif * k9 + dea * (1.0 - k9)
            difArr.append(dif)
            deaArr.append(dea)
            barArr.append((dif - dea) * 2.0)
        }
        return (difArr, deaArr, barArr)
    }

    private static func snappedSlot(index: Int, viewport: ChartViewport) -> (minX: CGFloat, maxX: CGFloat) {
        let step = viewport.geometry.candleStep
        let scale: CGFloat = 2.0
        let rel = CGFloat(index - viewport.startIndex)
        let x0 = (((rel - 0.5) * step + viewport.pixelShift) * scale).rounded(.toNearestOrAwayFromZero) / scale
        let x1 = (((rel + 0.5) * step + viewport.pixelShift) * scale).rounded(.toNearestOrAwayFromZero) / scale
        return (x0, max(x0 + 0.5, x1))
    }
}

// MARK: - 入口行

struct SettingsChartStyleEntryRow: View {
    let settings: SettingsStore
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 10) {
            SettingsRowBadge(
                systemName: "chart.bar.xaxis",
                color: HomeSurfaceTheme.accentColor(for: colorScheme)
            )
            Text(SettingsChartStyleContent.entryTitle)
            Spacer()
            Text(SettingsChartStyleContent.summarySubtitle(
                candleStyle: settings.settings.candleGlyphStyle,
                subChartStyle: settings.settings.subChartBarStyle
            ))
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.tail)
        }
    }
}

// MARK: - 主设置页

public struct SettingsChartStyleView: View {
    private enum StyleScope: String, CaseIterable {
        case mainChart = "主图形态"
        case subChart = "副图柱图形态"
    }

    private let settings: SettingsStore
    private let controller: ChartStyleSelectionController
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var activeScope: StyleScope = .mainChart
    @State private var toast = ToastState()

    public init(settings: SettingsStore) {
        self.settings = settings
        self.controller = ChartStyleSelectionController.shared(for: settings)
    }

    private var effectiveScheme: AppColorScheme {
        resolveColorScheme(displayMode: settings.settings.displayMode, traitIsDark: colorScheme == .dark)
    }

    public var body: some View {
        Group {
            if verticalSizeClass == .compact {
                Form {
                    Section("实时联动预览") { previewCardContent(height: 176) }
                    scopePickerSection
                    styleListSections
                }
            } else {
                VStack(spacing: 0) {
                    previewCardContent(height: 224)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                    Form {
                        scopePickerSection
                        styleListSections
                    }
                }
            }
        }
        .navigationTitle(SettingsChartStyleContent.pageTitle)
        .toastOverlay(toast.message)
        .onAppear {
            controller.syncFromStore(settings.settings.candleGlyphStyle)
            controller.syncSubChartFromStore(settings.settings.subChartBarStyle)
        }
        .onChange(of: settings.settings.candleGlyphStyle) { _, storeStyle in
            controller.syncFromStore(storeStyle)
        }
        .onChange(of: settings.settings.subChartBarStyle) { _, storeStyle in
            controller.syncSubChartFromStore(storeStyle)
        }
        .onChange(of: controller.failureSequence) { _, _ in
            if let msg = controller.lastFailureMessage {
                presentToast(msg)
            }
        }
    }

    private var scopePickerSection: some View {
        Section {
            Picker("形态维度", selection: $activeScope) {
                ForEach(StyleScope.allCases, id: \.self) { scope in
                    Text(scope.rawValue).tag(scope)
                }
            }
            .pickerStyle(.segmented)
        }
    }

    @ViewBuilder
    private var styleListSections: some View {
        if activeScope == .mainChart {
            ForEach(CandleGlyphGroup.allCases, id: \.self) { group in
                groupSection(group)
            }
        } else {
            subChartSection
        }
    }

    private func previewCardContent(height: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(SettingsChartStyleContent.summarySubtitle(
                    candleStyle: controller.selectedStyle,
                    subChartStyle: controller.selectedSubChartStyle
                ))
                .font(.subheadline.weight(.semibold))
                Spacer()
                Text(controller.selectedStyle.group.title)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            CandleGlyphPreviewCanvas(
                style: controller.selectedStyle,
                subChartStyle: controller.selectedSubChartStyle,
                scheme: effectiveScheme
            )
            .frame(height: height)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.secondary.opacity(0.25), lineWidth: 1)
            )
            Text(activeScope == .mainChart
                 ? controller.selectedStyle.shortDescription
                 : controller.selectedSubChartStyle.shortDescription)
                .font(.footnote)
                .foregroundStyle(.secondary)
            if controller.selectedStyle == .heikinAshi {
                Text(SettingsChartStyleContent.heikinAshiNote)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func groupSection(_ group: CandleGlyphGroup) -> some View {
        Section(SettingsChartStyleContent.groupHeader(for: group)) {
            ForEach(SettingsChartStyleContent.styles(in: group), id: \.self) { style in
                Button {
                    controller.select(style)
                } label: {
                    styleRow(
                        title: style.displayName,
                        subtitle: style.shortDescription,
                        isSelected: controller.selectedStyle == style
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var subChartSection: some View {
        Section(SettingsChartStyleContent.subChartSectionTitle) {
            ForEach(SubChartBarStyle.allCases, id: \.self) { style in
                Button {
                    controller.selectSubChartStyle(style)
                } label: {
                    let selected = controller.selectedSubChartStyle == style
                    styleRow(title: style.displayName, subtitle: style.shortDescription, isSelected: selected)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func styleRow(title: String, subtitle: String, isSelected: Bool) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body).foregroundStyle(.primary)
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 8)
            if isSelected {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(HomeSurfaceTheme.accentColor(for: colorScheme))
            }
        }
        .contentShape(Rectangle())
    }

    private func presentToast(_ message: String) {
        let token = toast.present(message)
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            toast.expire(token: token)
        }
    }
}
