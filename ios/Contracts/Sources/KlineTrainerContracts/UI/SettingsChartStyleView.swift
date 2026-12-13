// ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsChartStyleView.swift
// WP-A1：全局「K 线形态」设置页、实时预览画布与平台无关辅助模型。

import Foundation
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// MARK: - 平台无关纯内容与乐观状态机

public enum SettingsChartStyleContent {
    public static let pageTitle = "K 线形态"
    public static let entryTitle = "K 线形态"
    public static let heikinAshiNote =
        "仅切换主图视觉形态；平均 K 线模式下技术指标、画线吸附、十字光标读数与撮合价格仍严格使用真实 K 线价格。"

    public static func groupHeader(for group: CandleGlyphGroup) -> String {
        group.title
    }

    public static func styles(in group: CandleGlyphGroup) -> [CandleGlyphStyle] {
        group.styles
    }

    public static func summarySubtitle(for style: CandleGlyphStyle) -> String {
        style.displayName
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

    /// 生成预览画布使用的几何与序列快照（`heikinAshi` 仅切换渲染序列）。
    public static func previewRenderInput(
        for style: CandleGlyphStyle,
        size: CGSize
    ) -> (candles: ArraySlice<KLineCandle>, viewport: ChartViewport) {
        let base = previewSampleCandles
        let slice = style == .heikinAshi ? HeikinAshiTransform.candles(from: base)[...] : base[...]
        let insetFrame = CGRect(x: 8, y: 8, width: max(1, size.width - 16), height: max(1, size.height - 16))
        let count = slice.count
        let slotWidth = count > 0 ? insetFrame.width / CGFloat(count) : 8
        let geometry = ChartGeometry(
            candleStep: slotWidth,
            candleWidth: max(2, slotWidth * 0.68),
            gap: max(0.5, slotWidth * 0.32)
        )
        let priceRange = PriceRange.calculate(from: slice)
        let viewport = ChartViewport(
            startIndex: 0,
            visibleCount: count,
            pixelShift: insetFrame.minX + slotWidth * 0.5,
            geometry: geometry,
            priceRange: priceRange,
            mainChartFrame: insetFrame
        )
        return (slice, viewport)
    }
}

/// 平台无关的「K 线形态」乐观选择状态机：保证设置页点击即切换并在快速连点下防止旧任务回滚覆盖最新选择。
public struct OptimisticCandleGlyphStyleState: Equatable, Sendable {
    public private(set) var selectedStyle: CandleGlyphStyle
    private var latestToken: UInt64 = 0
    private var inFlightToken: UInt64 = 0

    public init(initialStyle: CandleGlyphStyle) {
        self.selectedStyle = initialStyle
    }

    public mutating func select(_ newStyle: CandleGlyphStyle) -> UInt64? {
        guard newStyle != selectedStyle else { return nil }
        selectedStyle = newStyle
        latestToken &+= 1
        inFlightToken = latestToken
        return latestToken
    }

    public mutating func completeSuccess(token: UInt64) {
        if inFlightToken == token {
            inFlightToken = 0
        }
    }

    public mutating func failAndRollbackIfLatest(token: UInt64, storeStyle: CandleGlyphStyle) {
        if latestToken == token {
            selectedStyle = storeStyle
            inFlightToken = 0
        }
    }

    public mutating func syncFromStore(_ storeStyle: CandleGlyphStyle) {
        guard inFlightToken == 0, selectedStyle != storeStyle else { return }
        selectedStyle = storeStyle
    }
}

// MARK: - 入口行与实时预览画布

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
            Text(SettingsChartStyleContent.summarySubtitle(for: settings.settings.candleGlyphStyle))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }
}

struct CandleGlyphPreviewCanvas: View {
    let style: CandleGlyphStyle
    let scheme: AppColorScheme

    var body: some View {
        #if canImport(UIKit)
        UIKitCandleGlyphPreviewView(style: style, scheme: scheme)
        #else
        HostCandleGlyphPreviewCanvas(style: style, scheme: scheme)
        #endif
    }
}

#if canImport(UIKit)
private struct UIKitCandleGlyphPreviewView: UIViewRepresentable {
    let style: CandleGlyphStyle
    let scheme: AppColorScheme

    func makeUIView(context: Context) -> PreviewUIView {
        let view = PreviewUIView()
        view.isOpaque = false
        view.style = style
        view.scheme = scheme
        return view
    }

    func updateUIView(_ uiView: PreviewUIView, context: Context) {
        if uiView.style != style || uiView.scheme != scheme {
            uiView.style = style
            uiView.scheme = scheme
            uiView.setNeedsDisplay()
        }
    }

    final class PreviewUIView: UIView {
        var style: CandleGlyphStyle = .default
        var scheme: AppColorScheme = .light

        override func layoutSubviews() {
            super.layoutSubviews()
            setNeedsDisplay()
        }

        override func draw(_ rect: CGRect) {
            guard let ctx = UIGraphicsGetCurrentContext(), bounds.width > 10, bounds.height > 10 else {
                return
            }
            let palette = UIChartPalette.forScheme(scheme)
            palette.background.setFill()
            ctx.fill(bounds)

            let preview = SettingsChartStyleContent.previewRenderInput(for: style, size: bounds.size)
            let mapper = CoordinateMapper(
                viewport: preview.viewport,
                displayScale: max(1, traitCollection.displayScale)
            )
            drawGrid(ctx: ctx, frame: preview.viewport.mainChartFrame, palette: palette)
            CandleGlyphUIKitRenderer.draw(
                ctx: ctx,
                mapper: mapper,
                candles: preview.candles,
                palette: palette,
                style: style
            )
        }

        private func drawGrid(ctx: CGContext, frame: CGRect, palette: UIChartPalette) {
            ctx.saveGState()
            ctx.setStrokeColor(palette.gridLine.cgColor)
            ctx.setLineWidth(0.5)
            ctx.setLineDash(phase: 0, lengths: [3, 3])
            for step in 1...3 {
                let y = frame.minY + frame.height * CGFloat(step) / 4.0
                ctx.move(to: CGPoint(x: frame.minX, y: y))
                ctx.addLine(to: CGPoint(x: frame.maxX, y: y))
            }
            ctx.strokePath()
            ctx.restoreGState()
        }
    }
}
#endif

private struct HostCandleGlyphPreviewCanvas: View {
    let style: CandleGlyphStyle
    let scheme: AppColorScheme

    var body: some View {
        let palette = AppPalette.forScheme(scheme)
        Canvas { context, size in
            guard size.width > 10, size.height > 10 else { return }
            let preview = SettingsChartStyleContent.previewRenderInput(for: style, size: size)
            let mapper = CoordinateMapper(viewport: preview.viewport, displayScale: 2.0)
            let glyphs = CandleGlyphLayout.classicGlyphs(for: preview.candles, mapper: mapper, style: style)
            for item in glyphs {
                let color = swiftUIColor(item.isUp ? palette.candleUp : palette.candleDown)
                context.fill(Path(item.bodyRect), with: .color(color))
            }
        }
        .background(swiftUIColor(palette.background))
    }

    private func swiftUIColor(_ rgba: AppColorRGBA) -> Color {
        Color(.sRGB, red: rgba.red, green: rgba.green, blue: rgba.blue, opacity: rgba.alpha)
    }
}

// MARK: - 主设置页

public struct SettingsChartStyleView: View {
    private let settings: SettingsStore
    @Environment(\.colorScheme) private var colorScheme
    @State private var selectionState: OptimisticCandleGlyphStyleState
    @State private var toast = ToastState()

    public init(settings: SettingsStore) {
        self.settings = settings
        self._selectionState = State(
            initialValue: OptimisticCandleGlyphStyleState(initialStyle: settings.settings.candleGlyphStyle)
        )
    }

    private var effectiveScheme: AppColorScheme {
        resolveColorScheme(displayMode: settings.settings.displayMode, traitIsDark: colorScheme == .dark)
    }

    public var body: some View {
        Form {
            previewSection
            ForEach(CandleGlyphGroup.allCases, id: \.self) { group in
                groupSection(group)
            }
        }
        .navigationTitle(SettingsChartStyleContent.pageTitle)
        .toastOverlay(toast.message)
        .onChange(of: settings.settings.candleGlyphStyle) { _, storeStyle in
            selectionState.syncFromStore(storeStyle)
        }
    }

    private var previewSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text(selectionState.selectedStyle.displayName)
                        .font(.headline)
                    Spacer()
                    Text(selectionState.selectedStyle.group.title)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                CandleGlyphPreviewCanvas(
                    style: selectionState.selectedStyle,
                    scheme: effectiveScheme
                )
                .frame(height: 156)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.secondary.opacity(0.25), lineWidth: 1)
                )
                Text(selectionState.selectedStyle.shortDescription)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
        } header: {
            Text("实时预览")
        } footer: {
            if selectionState.selectedStyle == .heikinAshi {
                Text(SettingsChartStyleContent.heikinAshiNote)
            }
        }
    }

    private func groupSection(_ group: CandleGlyphGroup) -> some View {
        Section(SettingsChartStyleContent.groupHeader(for: group)) {
            ForEach(SettingsChartStyleContent.styles(in: group), id: \.self) { style in
                Button {
                    selectStyle(style)
                } label: {
                    styleRow(style)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func styleRow(_ style: CandleGlyphStyle) -> some View {
        let isSelected = selectionState.selectedStyle == style
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(style.displayName)
                    .font(.body)
                    .foregroundStyle(.primary)
                Text(style.shortDescription)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            if isSelected {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(HomeSurfaceTheme.accentColor(for: colorScheme))
            }
        }
        .contentShape(Rectangle())
    }

    private func selectStyle(_ style: CandleGlyphStyle) {
        guard let token = selectionState.select(style) else { return }
        Task {
            do {
                try await settings.update { $0.candleGlyphStyle = style }
                selectionState.completeSuccess(token: token)
            } catch {
                selectionState.failAndRollbackIfLatest(
                    token: token,
                    storeStyle: settings.settings.candleGlyphStyle
                )
                presentToast("保存失败，请重试")
            }
        }
    }

    private func presentToast(_ message: String) {
        let token = toast.present(message)
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            toast.expire(token: token)
        }
    }
}
