#if canImport(UIKit)
import UIKit
import CoreGraphics

extension KLineView {

    func drawIndicatorLegend(ctx: CGContext, legend: IndicatorLegendData?, mainFrame: CGRect, scheme: AppColorScheme) {
        guard let legend else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }

        drawLegendRow(
            items: legend.mainItems,
            origin: CGPoint(x: mainFrame.minX + 6, y: mainFrame.minY + 4),
            maxX: mainFrame.maxX - 48,
            scheme: scheme
        )
        for row in legend.subChartRows {
            drawLegendRow(
                items: row.items,
                origin: CGPoint(x: row.frame.minX + 6, y: row.frame.minY + 3),
                maxX: row.frame.maxX - 36,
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
