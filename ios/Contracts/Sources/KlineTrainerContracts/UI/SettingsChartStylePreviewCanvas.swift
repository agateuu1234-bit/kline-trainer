// Kline Trainer Swift Contracts — 主图 + 副图联动实时预览画布（UIKit 主路径同源渲染）

import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

struct CandleGlyphPreviewCanvas: View {
    let style: CandleGlyphStyle
    let subChartStyle: SubChartBarStyle
    let scheme: AppColorScheme
    let chartSkin: AppChartSkin

    init(
        style: CandleGlyphStyle,
        subChartStyle: SubChartBarStyle = .classicBars,
        scheme: AppColorScheme,
        chartSkin: AppChartSkin = .default
    ) {
        self.style = style
        self.subChartStyle = subChartStyle
        self.scheme = scheme
        self.chartSkin = chartSkin
    }

    private var effectiveScheme: AppColorScheme {
        chartSkin.effectiveColorScheme(for: scheme)
    }

    var body: some View {
        #if canImport(UIKit)
        UIKitCandleGlyphPreviewView(
            style: style,
            subChartStyle: subChartStyle,
            scheme: effectiveScheme,
            chartSkin: chartSkin
        )
        #else
        HostCandleGlyphPreviewCanvas(
            style: style,
            subChartStyle: subChartStyle,
            scheme: effectiveScheme,
            chartSkin: chartSkin
        )
        #endif
    }
}

#if canImport(UIKit)
private struct UIKitCandleGlyphPreviewView: UIViewRepresentable {
    let style: CandleGlyphStyle
    let subChartStyle: SubChartBarStyle
    let scheme: AppColorScheme
    let chartSkin: AppChartSkin

    func makeUIView(context: Context) -> PreviewUIView {
        let view = PreviewUIView()
        view.isOpaque = false
        view.style = style
        view.subChartStyle = subChartStyle
        view.scheme = scheme
        view.chartSkin = chartSkin
        return view
    }

    func updateUIView(_ uiView: PreviewUIView, context: Context) {
        if uiView.style != style || uiView.subChartStyle != subChartStyle
            || uiView.scheme != scheme || uiView.chartSkin != chartSkin {
            uiView.style = style
            uiView.subChartStyle = subChartStyle
            uiView.scheme = scheme
            uiView.chartSkin = chartSkin
            uiView.setNeedsDisplay()
        }
    }

    final class PreviewUIView: UIView {
        var style: CandleGlyphStyle = .default
        var subChartStyle: SubChartBarStyle = .default
        var scheme: AppColorScheme = .light
        var chartSkin: AppChartSkin = .default

        override func layoutSubviews() {
            super.layoutSubviews()
            setNeedsDisplay()
        }

        override func draw(_ rect: CGRect) {
            guard let ctx = UIGraphicsGetCurrentContext(), bounds.width > 10, bounds.height > 10 else {
                return
            }
            let effectiveScheme = chartSkin.effectiveColorScheme(for: scheme)
            let palette = UIChartPalette.palette(for: effectiveScheme, skin: chartSkin)
            palette.background.setFill()
            ctx.fill(bounds)

            let preview = SettingsChartStyleContent.linkedPreviewData(candleStyle: style, size: bounds.size)
            let scale = max(1, traitCollection.displayScale)
            let mapper = CoordinateMapper(viewport: preview.mainViewport, displayScale: scale)

            drawGrid(ctx: ctx, frame: preview.mainFrame, palette: palette)
            ctx.saveGState()
            ctx.clip(to: preview.mainFrame)
            CandleGlyphUIKitRenderer.draw(
                ctx: ctx,
                mapper: mapper,
                candles: preview.candles,
                palette: palette,
                style: style
            )
            ctx.restoreGState()

            drawDivider(
                ctx: ctx,
                y: (preview.mainFrame.maxY + preview.volumeSlot.plotFrame.minY) * 0.5,
                width: bounds.width,
                palette: palette
            )
            drawSubChartSlot(ctx: ctx, slot: preview.volumeSlot, palette: palette, scale: scale)

            drawDivider(
                ctx: ctx,
                y: (preview.volumeSlot.plotFrame.maxY + preview.macdSlot.plotFrame.minY) * 0.5,
                width: bounds.width,
                palette: palette
            )
            drawSubChartSlot(ctx: ctx, slot: preview.macdSlot, palette: palette, scale: scale)
        }

        private func drawSubChartSlot(
            ctx: CGContext,
            slot: SubChartRenderData,
            palette: UIChartPalette,
            scale: CGFloat
        ) {
            guard slot.plotFrame.width > 0, slot.plotFrame.height > 0 else { return }
            ctx.saveGState()
            ctx.clip(to: slot.plotFrame)
            if let zeroY = slot.zeroLineY {
                ctx.setStrokeColor(palette.subChartZeroLine.cgColor)
                ctx.setLineWidth(0.6)
                ctx.setLineDash(phase: 0, lengths: [3, 3])
                ctx.move(to: CGPoint(x: slot.plotFrame.minX, y: zeroY))
                ctx.addLine(to: CGPoint(x: slot.plotFrame.maxX, y: zeroY))
                ctx.strokePath()
                ctx.setLineDash(phase: 0, lengths: [])
            }
            SubChartBarUIKitRenderer.draw(
                ctx: ctx,
                slot: slot,
                style: subChartStyle,
                palette: palette,
                scheme: chartSkin.effectiveColorScheme(for: scheme),
                skin: chartSkin,
                displayScale: scale
            )
            drawPolylines(ctx: ctx, polylines: slot.polylines)
            ctx.restoreGState()
        }

        private func drawPolylines(ctx: CGContext, polylines: [SubChartPolyline]) {
            let effectiveScheme = chartSkin.effectiveColorScheme(for: scheme)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            for line in polylines {
                let fg = IndicatorColorPalette.uiColor(line.resolvedColor(for: effectiveScheme, skin: chartSkin)).cgColor
                ctx.setStrokeColor(fg)
                ctx.setLineWidth(line.lineWidth)
                for seg in line.segments where seg.count >= 2 {
                    ctx.move(to: seg[0])
                    for pt in seg.dropFirst() { ctx.addLine(to: pt) }
                    ctx.strokePath()
                }
            }
        }

        private func drawDivider(ctx: CGContext, y: CGFloat, width: CGFloat, palette: UIChartPalette) {
            ctx.setStrokeColor(palette.gridLine.cgColor)
            ctx.setLineWidth(0.5)
            ctx.move(to: CGPoint(x: 0, y: y))
            ctx.addLine(to: CGPoint(x: width, y: y))
            ctx.strokePath()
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
