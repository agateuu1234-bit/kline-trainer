#if canImport(UIKit)
import UIKit
import CoreGraphics

extension KLineView {

    func drawIndicatorLegend(ctx: CGContext, legend: IndicatorLegendData?, mainFrame: CGRect, scheme: AppColorScheme) {
        guard let legend else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        UIGraphicsPushContext(ctx)
        defer { UIGraphicsPopContext() }

        drawMainLegend(ctx: ctx, legend: legend, mainFrame: mainFrame, scheme: scheme)
        drawSubChartLegends(rows: legend.subChartRows, scheme: scheme)
    }

    private func drawMainLegend(
        ctx: CGContext,
        legend: IndicatorLegendData,
        mainFrame: CGRect,
        scheme: AppColorScheme
    ) {
        guard legend.mainSafeBandHeight >= 14, !legend.mainRows.isEmpty else { return }
        let hit = legend.mainHitRect
        if legend.isMainExpanded, hit.width > 0, hit.height > 0 {
            let palette = UIChartPalette.forScheme(scheme)
            let backdrop = UIBezierPath(roundedRect: hit, cornerRadius: 6)
            ctx.setFillColor(palette.background.withAlphaComponent(0.88).cgColor)
            ctx.addPath(backdrop.cgPath)
            ctx.fillPath()

            let hairline = 1.0 / max(1, traitCollection.displayScale)
            ctx.setStrokeColor(palette.gridLine.cgColor)
            ctx.setLineWidth(hairline)
            ctx.addPath(backdrop.cgPath)
            ctx.strokePath()
        }

        let clipRect = (hit.width > 0 && hit.height > 0) ? hit : mainFrame
        if clipRect.width > 0 && clipRect.height > 0 {
            ctx.saveGState()
            ctx.clip(to: clipRect)
            for row in legend.mainRows where row.frame.minY < clipRect.maxY {
                drawLegendRow(
                    items: row.items,
                    origin: row.frame.origin,
                    maxX: row.frame.maxX,
                    scheme: scheme
                )
            }
            ctx.restoreGState()
        }
    }

    private func drawSubChartLegends(rows: [SubChartLegendRow], scheme: AppColorScheme) {
        for row in rows where row.frame.width > 0 && row.frame.height > 0 {
            let subBand = IndicatorLegendLayout.subSafeBandHeight(for: row.frame.height)
            guard subBand >= 12 else { continue }
            let originY = row.frame.minY + max(1, (subBand - 12) * 0.5)
            drawLegendRow(
                items: row.items,
                origin: CGPoint(x: row.frame.minX + 6, y: originY),
                maxX: row.frame.maxX - 8,
                scheme: scheme
            )
        }
    }

    private func drawLegendRow(
        items: [IndicatorLegendItem],
        origin: CGPoint,
        maxX: CGFloat,
        scheme: AppColorScheme
    ) {
        guard !items.isEmpty, origin.x < maxX else { return }
        let font = UIFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium)
        var cursorX = origin.x
        for item in items {
            let color = IndicatorColorPalette.uiColor(item.resolvedColor(for: scheme))
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
            let size = (item.text as NSString).size(withAttributes: attrs)
            if cursorX + size.width > maxX { break }
            (item.text as NSString).draw(at: CGPoint(x: cursorX, y: origin.y), withAttributes: attrs)
            cursorX += size.width + 8
        }
    }
}
#endif
