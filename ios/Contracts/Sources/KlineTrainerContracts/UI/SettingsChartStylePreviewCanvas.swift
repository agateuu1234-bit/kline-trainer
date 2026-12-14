// Kline Trainer Swift Contracts — K 线形态实时预览画布（UIKit 主图同源渲染 + Host SwiftUI 预览）

import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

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
            drawGrid(in: &context, size: size, palette: palette)
            drawGlyphs(in: &context, candles: preview.candles, mapper: mapper, palette: palette)
        }
        .background(swiftUIColor(palette.background))
    }

    private func drawGrid(in context: inout GraphicsContext, size: CGSize, palette: AppPalette) {
        let gridColor = swiftUIColor(palette.gridLine)
        for step in 1...3 {
            let y = size.height * CGFloat(step) / 4.0
            var path = Path()
            path.move(to: CGPoint(x: 0, y: y))
            path.addLine(to: CGPoint(x: size.width, y: y))
            context.stroke(path, with: .color(gridColor), lineWidth: 0.7)
        }
    }

    private func drawGlyphs(
        in context: inout GraphicsContext,
        candles: ArraySlice<KLineCandle>,
        mapper: CoordinateMapper,
        palette: AppPalette
    ) {
        switch style {
        case .allSolid, .hollowUpSolidDown, .allHollow, .bodyOnlyNoWick, .heikinAshi:
            drawClassic(in: &context, candles: candles, mapper: mapper, palette: palette)
        case .ohlcBar:
            drawOHLC(in: &context, candles: candles, mapper: mapper, palette: palette)
        case .tightWaterfallBlocks:
            drawWaterfall(in: &context, candles: candles, mapper: mapper, palette: palette)
        case .roundedCapsule:
            drawCapsules(in: &context, candles: candles, mapper: mapper, palette: palette)
        case .dumbbell:
            drawDumbbells(in: &context, candles: candles, mapper: mapper, palette: palette)
        case .ellipseBubble:
            drawEllipses(in: &context, candles: candles, mapper: mapper, palette: palette)
        case .soft3DCylinder:
            drawCylinders(in: &context, candles: candles, mapper: mapper, palette: palette)
        case .stepRibbonBlocks:
            drawStepRibbon(in: &context, candles: candles, mapper: mapper, palette: palette)
        }
    }

    private func drawClassic(
        in context: inout GraphicsContext,
        candles: ArraySlice<KLineCandle>,
        mapper: CoordinateMapper,
        palette: AppPalette
    ) {
        let up = swiftUIColor(palette.candleUp)
        let down = swiftUIColor(palette.candleDown)
        CandleGlyphLayout.forEachClassicGlyph(for: candles, mapper: mapper, style: style) { glyph in
            let color = glyph.isUp ? up : down
            for seg in [glyph.fullWick, glyph.upperWick, glyph.lowerWick].compactMap({ $0 }) {
                context.stroke(linePath(from: seg.start, to: seg.end), with: .color(color), lineWidth: 1.0)
            }
            if glyph.isHollow {
                let inset = glyph.bodyRect.insetBy(dx: 0.5, dy: 0.5)
                if inset.width > 0, inset.height > 0 {
                    context.stroke(Path(inset), with: .color(color), lineWidth: 1.0)
                } else {
                    context.fill(Path(glyph.bodyRect), with: .color(color))
                }
            } else {
                context.fill(Path(glyph.bodyRect), with: .color(color))
            }
        }
    }

    private func drawOHLC(
        in context: inout GraphicsContext,
        candles: ArraySlice<KLineCandle>,
        mapper: CoordinateMapper,
        palette: AppPalette
    ) {
        let up = swiftUIColor(palette.candleUp)
        let down = swiftUIColor(palette.candleDown)
        CandleGlyphLayout.forEachOHLCBarGlyph(for: candles, mapper: mapper) { glyph in
            let color = glyph.isUp ? up : down
            var path = Path()
            for seg in [glyph.spine, glyph.openTick, glyph.closeTick] {
                path.move(to: seg.start)
                path.addLine(to: seg.end)
            }
            context.stroke(path, with: .color(color), lineWidth: glyph.lineWidth)
        }
    }

    private func drawWaterfall(
        in context: inout GraphicsContext,
        candles: ArraySlice<KLineCandle>,
        mapper: CoordinateMapper,
        palette: AppPalette
    ) {
        let up = swiftUIColor(palette.candleUp)
        let down = swiftUIColor(palette.candleDown)
        CandleGlyphLayout.forEachWaterfallBlockGlyph(for: candles, mapper: mapper) { glyph in
            context.fill(Path(glyph.rect), with: .color(glyph.isUp ? up : down))
        }
    }

    private func drawCapsules(
        in context: inout GraphicsContext,
        candles: ArraySlice<KLineCandle>,
        mapper: CoordinateMapper,
        palette: AppPalette
    ) {
        let up = swiftUIColor(palette.candleUp)
        let down = swiftUIColor(palette.candleDown)
        let upOuter = swiftUIColor(palette.candleUp, alphaScale: CandleGlyphAlpha.capsuleOuter)
        let downOuter = swiftUIColor(palette.candleDown, alphaScale: CandleGlyphAlpha.capsuleOuter)
        CandleGlyphLayout.forEachCapsuleGlyph(for: candles, mapper: mapper) { glyph in
            let outer = Path(roundedRect: glyph.outerRect, cornerRadius: glyph.cornerRadius)
            let inner = Path(roundedRect: glyph.innerRect, cornerRadius: glyph.cornerRadius)
            context.fill(outer, with: .color(glyph.isUp ? upOuter : downOuter))
            context.fill(inner, with: .color(glyph.isUp ? up : down))
        }
    }

    private func drawDumbbells(
        in context: inout GraphicsContext,
        candles: ArraySlice<KLineCandle>,
        mapper: CoordinateMapper,
        palette: AppPalette
    ) {
        let up = swiftUIColor(palette.candleUp)
        let down = swiftUIColor(palette.candleDown)
        let upSpine = swiftUIColor(palette.candleUp, alphaScale: CandleGlyphAlpha.dumbbellSpine)
        let downSpine = swiftUIColor(palette.candleDown, alphaScale: CandleGlyphAlpha.dumbbellSpine)
        CandleGlyphLayout.forEachDumbbellGlyph(for: candles, mapper: mapper) { glyph in
            let color = glyph.isUp ? up : down
            let spineColor = glyph.isUp ? upSpine : downSpine
            drawDumbbell(glyph, in: &context, color: color, spineColor: spineColor)
        }
    }

    private func drawDumbbell(
        _ glyph: DumbbellGlyph,
        in context: inout GraphicsContext,
        color: Color,
        spineColor: Color
    ) {
        let spinePath = linePath(from: glyph.spine.start, to: glyph.spine.end)
        let stemPath = linePath(from: glyph.stem.start, to: glyph.stem.end)
        context.stroke(spinePath, with: .color(spineColor), lineWidth: 1.0)
        context.stroke(stemPath, with: .color(color), lineWidth: glyph.stemLineWidth)
        let closeRect = circleRect(center: glyph.closeCenter, radius: glyph.closeRadius)
        let openRect = circleRect(center: glyph.openCenter, radius: glyph.openRadius)
        let fillColor = GraphicsContext.Shading.color(color)
        let closePath = Path(ellipseIn: closeRect)
        let openPath = Path(ellipseIn: openRect)
        context.fill(closePath, with: fillColor)
        context.fill(openPath, with: fillColor)
    }

    private func drawEllipses(
        in context: inout GraphicsContext,
        candles: ArraySlice<KLineCandle>,
        mapper: CoordinateMapper,
        palette: AppPalette
    ) {
        let up = swiftUIColor(palette.candleUp, alphaScale: CandleGlyphAlpha.ellipseFill)
        let down = swiftUIColor(palette.candleDown, alphaScale: CandleGlyphAlpha.ellipseFill)
        CandleGlyphLayout.forEachEllipseBubbleGlyph(for: candles, mapper: mapper) { glyph in
            context.fill(Path(ellipseIn: glyph.rect), with: .color(glyph.isUp ? up : down))
        }
    }

    private func drawCylinders(
        in context: inout GraphicsContext,
        candles: ArraySlice<KLineCandle>,
        mapper: CoordinateMapper,
        palette: AppPalette
    ) {
        let upStops: [Gradient.Stop] = [
            .init(color: swiftUIColor(palette.candleUp), location: 0),
            .init(color: swiftUIColor(palette.candleUpCylinderHighlight), location: 0.35),
            .init(color: swiftUIColor(palette.candleUp), location: 1)
        ]
        let downStops: [Gradient.Stop] = [
            .init(color: swiftUIColor(palette.candleDown), location: 0),
            .init(color: swiftUIColor(palette.candleDownCylinderHighlight), location: 0.35),
            .init(color: swiftUIColor(palette.candleDown), location: 1)
        ]
        CandleGlyphLayout.forEachCylinderGlyph(for: candles, mapper: mapper) { glyph in
            let path = Path(roundedRect: glyph.rect, cornerRadius: glyph.cornerRadius)
            let gradient = Gradient(stops: glyph.isUp ? upStops : downStops)
            context.fill(
                path,
                with: .linearGradient(
                    gradient,
                    startPoint: CGPoint(x: glyph.rect.minX, y: glyph.rect.midY),
                    endPoint: CGPoint(x: glyph.rect.maxX, y: glyph.rect.midY)
                )
            )
        }
    }

    private func drawStepRibbon(
        in context: inout GraphicsContext,
        candles: ArraySlice<KLineCandle>,
        mapper: CoordinateMapper,
        palette: AppPalette
    ) {
        let upBlock = swiftUIColor(palette.candleUp, alphaScale: CandleGlyphAlpha.stepUpBlock)
        let downBlock = swiftUIColor(palette.candleDown, alphaScale: CandleGlyphAlpha.stepDownBlock)
        var stepPath = Path()
        CandleGlyphLayout.forEachStepRibbonItem(for: candles, mapper: mapper) { item in
            context.fill(Path(item.block.rect), with: .color(item.block.isUp ? upBlock : downBlock))
            if item.startsNewRun {
                stepPath.move(to: item.stepStart)
            } else {
                stepPath.addLine(to: item.stepStart)
            }
            stepPath.addLine(to: item.stepEnd)
        }
        context.stroke(
            stepPath,
            with: .color(swiftUIColor(palette.candleStepLine)),
            style: StrokeStyle(lineWidth: 1.9, lineCap: .round, lineJoin: .round)
        )
    }

    private func linePath(from start: CGPoint, to end: CGPoint) -> Path {
        var path = Path()
        path.move(to: start)
        path.addLine(to: end)
        return path
    }

    private func circleRect(center: CGPoint, radius: CGFloat) -> CGRect {
        CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
    }

    private func swiftUIColor(_ rgba: AppColorRGBA, alphaScale: Double = 1.0) -> Color {
        Color(.sRGB, red: rgba.red, green: rgba.green, blue: rgba.blue, opacity: rgba.alpha * alphaScale)
    }
}
