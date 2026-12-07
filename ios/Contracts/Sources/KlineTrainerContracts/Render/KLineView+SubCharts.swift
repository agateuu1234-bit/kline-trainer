#if canImport(UIKit)
import UIKit
import CoreGraphics

extension KLineView {

    func drawSubCharts(ctx: CGContext, subCharts: [SubChartRenderData], scheme: AppColorScheme) {
        let scale = max(1, traitCollection.displayScale)
        let palette = UIChartPalette.forScheme(scheme)
        for slot in subCharts where slot.frame.width > 0 && slot.frame.height > 0 {
            ctx.saveGState()
            defer { ctx.restoreGState() }
            ctx.clip(to: slot.frame)

            drawSubChartDivider(ctx: ctx, frame: slot.frame, palette: palette, scale: scale)
            if slot.plotFrame.width > 0 && slot.plotFrame.height > 0 {
                ctx.saveGState()
                ctx.clip(to: slot.plotFrame)
                drawSubChartRefLines(ctx: ctx, slot: slot, palette: palette, scale: scale)
                drawSubChartBars(ctx: ctx, bars: slot.bars, scheme: scheme)
                drawSubChartPolylines(ctx: ctx, polylines: slot.polylines, scheme: scheme)
                ctx.restoreGState()
            }
            drawSubChartLabels(ctx: ctx, labels: slot.axisLabels)
        }
    }

    private func drawSubChartDivider(
        ctx: CGContext,
        frame: CGRect,
        palette: UIChartPalette,
        scale: CGFloat
    ) {
        ctx.setStrokeColor(palette.gridLine.cgColor)
        ctx.setLineWidth(1 / scale)
        ctx.move(to: CGPoint(x: frame.minX, y: frame.minY))
        ctx.addLine(to: CGPoint(x: frame.maxX, y: frame.minY))
        ctx.strokePath()
    }

    private func drawSubChartRefLines(
        ctx: CGContext,
        slot: SubChartRenderData,
        palette: UIChartPalette,
        scale: CGFloat
    ) {
        ctx.setStrokeColor(palette.gridLine.cgColor)
        ctx.setLineWidth(1 / scale)
        let plot = slot.plotFrame

        if let zeroY = slot.zeroLineY, zeroY >= plot.minY && zeroY <= plot.maxY {
            ctx.setLineDash(phase: 0, lengths: [3 / scale, 3 / scale])
            ctx.move(to: CGPoint(x: plot.minX, y: zeroY))
            ctx.addLine(to: CGPoint(x: plot.maxX, y: zeroY))
            ctx.strokePath()
            ctx.setLineDash(phase: 0, lengths: [])
        }

        guard !slot.referenceLines.isEmpty else { return }
        ctx.setLineDash(phase: 0, lengths: [4 / scale, 4 / scale])
        for line in slot.referenceLines where line.y >= plot.minY && line.y <= plot.maxY {
            ctx.move(to: CGPoint(x: plot.minX, y: line.y))
            ctx.addLine(to: CGPoint(x: plot.maxX, y: line.y))
            ctx.strokePath()
        }
        ctx.setLineDash(phase: 0, lengths: [])
    }

    private func drawSubChartBars(ctx: CGContext, bars: [SubChartBarItem], scheme: AppColorScheme) {
        for bar in bars where bar.rect.width > 0 && bar.rect.height > 0 {
            ctx.setFillColor(IndicatorColorPalette.uiColor(bar.resolvedColor(for: scheme)).cgColor)
            ctx.fill(bar.rect)
        }
    }

    private func drawSubChartPolylines(
        ctx: CGContext,
        polylines: [SubChartPolyline],
        scheme: AppColorScheme
    ) {
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        for line in polylines {
            let rgba = line.resolvedColor(for: scheme)
            let fgColor = IndicatorColorPalette.uiColor(rgba).cgColor
            let casingColor = IndicatorColorPalette.contrastCasingRGBA(for: rgba, scheme: scheme)
                .map { IndicatorColorPalette.uiColor($0).cgColor }
            let width = (line.lineWidth.isFinite && line.lineWidth > 0) ? line.lineWidth : 1.25
            let rawDash = line.dashPattern ?? []
            let casingWidth = width + 1.5
            let effectiveDash = (casingColor != nil && !rawDash.isEmpty)
                ? IndicatorColorPalette.casedDashPattern(rawDash, casingWidth: casingWidth)
                : rawDash
            ctx.setLineDash(phase: 0, lengths: effectiveDash)
            for segment in line.segments where segment.count >= 2 {
                if let casingColor {
                    ctx.setStrokeColor(casingColor)
                    ctx.setLineWidth(casingWidth)
                    ctx.move(to: segment[0])
                    for pt in segment.dropFirst() { ctx.addLine(to: pt) }
                    ctx.strokePath()
                }
                ctx.setStrokeColor(fgColor)
                ctx.setLineWidth(width)
                ctx.move(to: segment[0])
                for pt in segment.dropFirst() { ctx.addLine(to: pt) }
                ctx.strokePath()
            }
        }
        ctx.setLineDash(phase: 0, lengths: [])
    }

    private func drawSubChartLabels(ctx: CGContext, labels: [SubChartAxisLabel]) {
        for label in labels {
            let size = (label.text as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: 10)])
            let rect = CGRect(x: label.position.x, y: label.position.y, width: ceil(size.width) + 6, height: ceil(size.height) + 2)
            drawLabelBox(ctx: ctx, rect: rect, text: label.text)
        }
    }
}
#endif
