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

            drawSubChartDividerAndRefLines(ctx: ctx, slot: slot, palette: palette, scale: scale)
            drawSubChartBars(ctx: ctx, bars: slot.bars, scheme: scheme)
            drawSubChartPolylines(ctx: ctx, polylines: slot.polylines, scheme: scheme, scale: scale)
            drawSubChartLabels(ctx: ctx, labels: slot.axisLabels)
        }
    }

    private func drawSubChartDividerAndRefLines(
        ctx: CGContext,
        slot: SubChartRenderData,
        palette: UIChartPalette,
        scale: CGFloat
    ) {
        palette.gridLine.setStroke()
        ctx.setLineWidth(1 / scale)
        ctx.move(to: CGPoint(x: slot.frame.minX, y: slot.frame.minY))
        ctx.addLine(to: CGPoint(x: slot.frame.maxX, y: slot.frame.minY))
        ctx.strokePath()

        if let zeroY = slot.zeroLineY, zeroY >= slot.frame.minY && zeroY <= slot.frame.maxY {
            ctx.setLineDash(phase: 0, lengths: [3 / scale, 3 / scale])
            ctx.move(to: CGPoint(x: slot.frame.minX, y: zeroY))
            ctx.addLine(to: CGPoint(x: slot.frame.maxX, y: zeroY))
            ctx.strokePath()
            ctx.setLineDash(phase: 0, lengths: [])
        }

        guard !slot.referenceLines.isEmpty else { return }
        ctx.setLineDash(phase: 0, lengths: [4 / scale, 4 / scale])
        for line in slot.referenceLines where line.y >= slot.frame.minY && line.y <= slot.frame.maxY {
            ctx.move(to: CGPoint(x: slot.frame.minX, y: line.y))
            ctx.addLine(to: CGPoint(x: slot.frame.maxX, y: line.y))
            ctx.strokePath()
        }
        ctx.setLineDash(phase: 0, lengths: [])
    }

    private func drawSubChartBars(ctx: CGContext, bars: [SubChartBarItem], scheme: AppColorScheme) {
        for bar in bars where bar.rect.width > 0 && bar.rect.height > 0 {
            IndicatorColorPalette.uiColor(bar.resolvedColor(for: scheme)).setFill()
            ctx.fill(bar.rect)
        }
    }

    private func drawSubChartPolylines(
        ctx: CGContext,
        polylines: [SubChartPolyline],
        scheme: AppColorScheme,
        scale: CGFloat
    ) {
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        for line in polylines {
            IndicatorColorPalette.uiColor(line.resolvedColor(for: scheme)).setStroke()
            ctx.setLineWidth(line.lineWidth / max(1, scale * 0.5))
            if let dash = line.dashPattern, !dash.isEmpty {
                ctx.setLineDash(phase: 0, lengths: dash)
            } else {
                ctx.setLineDash(phase: 0, lengths: [])
            }
            for segment in line.segments where segment.count >= 2 {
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
