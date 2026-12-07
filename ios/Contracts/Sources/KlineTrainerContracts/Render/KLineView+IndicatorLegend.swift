#if canImport(UIKit)
import UIKit
import CoreGraphics

extension KLineView {

    func drawIndicatorLegend(
        ctx: CGContext,
        legend: IndicatorLegendData?,
        mainFrame: CGRect,
        periodBadgeRect: CGRect? = nil,
        scheme: AppColorScheme
    ) {
        guard let legend else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        UIGraphicsPushContext(ctx)
        defer { UIGraphicsPopContext() }

        drawSubChartLegends(rows: legend.subChartRows, scheme: scheme)
        drawMainLegend(
            ctx: ctx,
            legend: legend,
            mainFrame: mainFrame,
            periodBadgeRect: periodBadgeRect,
            scheme: scheme
        )
    }

    private static let expandedBackdropOpacity: Double = 0.88

    private func drawMainLegend(
        ctx: CGContext,
        legend: IndicatorLegendData,
        mainFrame: CGRect,
        periodBadgeRect: CGRect?,
        scheme: AppColorScheme
    ) {
        guard legend.mainSafeBandHeight >= 14, !legend.mainRows.isEmpty else { return }
        let hit = legend.mainHitRect
        if legend.isMainExpanded, hit.width > 0, hit.height > 0 {
            let palette = UIChartPalette.forScheme(scheme)
            let backdrop = UIBezierPath(roundedRect: hit, cornerRadius: 6)
            ctx.setFillColor(palette.background.withAlphaComponent(Self.expandedBackdropOpacity).cgColor)
            ctx.addPath(backdrop.cgPath)
            ctx.fillPath()

            let hairline = 1.0 / max(1, traitCollection.displayScale)
            ctx.setStrokeColor(palette.gridLine.cgColor)
            ctx.setLineWidth(hairline)
            ctx.addPath(backdrop.cgPath)
            ctx.strokePath()
        }

        let maxScroll = IndicatorLegendLayout.maxExpandedScrollOffset(for: legend)
        let scrollOffset = legend.isMainExpanded
            ? min(max(0, expandedLegendScrollOffset), maxScroll)
            : 0
        let clipRect = (hit.width > 0 && hit.height > 0) ? hit : mainFrame
        if clipRect.width > 0 && clipRect.height > 0 {
            ctx.saveGState()
            if let badge = periodBadgeRect, badge.width > 0, badge.height > 0 {
                let excluded = badge.insetBy(dx: -2, dy: -2)
                if excluded.intersects(clipRect) {
                    let clipPath = UIBezierPath(rect: clipRect)
                    clipPath.append(UIBezierPath(rect: excluded))
                    ctx.addPath(clipPath.cgPath)
                    ctx.clip(using: .evenOdd)
                } else {
                    ctx.clip(to: clipRect)
                }
            } else {
                ctx.clip(to: clipRect)
            }
            for row in legend.mainRows {
                let rowMinY = row.frame.minY - scrollOffset
                let rowMaxY = row.frame.maxY - scrollOffset
                guard rowMaxY > clipRect.minY, rowMinY < clipRect.maxY else { continue }
                drawLegendRow(
                    items: row.items,
                    origin: CGPoint(x: row.frame.minX, y: rowMinY),
                    maxX: row.frame.maxX,
                    scheme: scheme,
                    backdropOpacity: legend.isMainExpanded ? Self.expandedBackdropOpacity : 1.0
                )
            }
            if legend.isMainExpanded, maxScroll > 0 {
                drawExpandedLegendScrollbar(
                    ctx: ctx,
                    clipRect: clipRect,
                    periodBadgeRect: periodBadgeRect,
                    scrollOffset: scrollOffset,
                    maxScroll: maxScroll,
                    scheme: scheme
                )
            }
            ctx.restoreGState()
        }
    }

    private func drawExpandedLegendScrollbar(
        ctx: CGContext,
        clipRect: CGRect,
        periodBadgeRect: CGRect?,
        scrollOffset: CGFloat,
        maxScroll: CGFloat,
        scheme: AppColorScheme
    ) {
        let insetY: CGFloat = 4
        let minTopY = clipRect.minY + insetY
        let maxBottomY = clipRect.maxY - insetY
        let badgeClearTopY: CGFloat = {
            guard let badge = periodBadgeRect, badge.intersects(clipRect) else { return minTopY }
            return min(max(minTopY, badge.maxY + 4), max(minTopY, maxBottomY - 14))
        }()
        let trackTopY = max(minTopY, badgeClearTopY)
        let trackHeight = max(8, maxBottomY - trackTopY)
        let contentHeight = clipRect.height + maxScroll
        let thumbHeight = max(14, min(trackHeight, trackHeight * (clipRect.height / max(1, contentHeight))))
        let progress = maxScroll > 0 ? min(1, max(0, scrollOffset / maxScroll)) : 0
        let thumbY = trackTopY + (trackHeight - thumbHeight) * progress
        let pillRect = CGRect(x: clipRect.maxX - 4.5, y: thumbY, width: 2.5, height: thumbHeight)
        let palette = UIChartPalette.forScheme(scheme)
        ctx.setFillColor(palette.text.withAlphaComponent(0.30).cgColor)
        let pillPath = UIBezierPath(roundedRect: pillRect, cornerRadius: 1.25)
        ctx.addPath(pillPath.cgPath)
        ctx.fillPath()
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
        scheme: AppColorScheme,
        backdropOpacity: Double = 1.0
    ) {
        guard !items.isEmpty, origin.x < maxX else { return }
        let font = UIFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium)
        var cursorX = origin.x
        for item in items {
            let color = IndicatorColorPalette.uiColor(
                IndicatorColorPalette.legibleTextRGBA(
                    for: item.resolvedColor(for: scheme),
                    scheme: scheme,
                    minContrast: 4.5,
                    backdropOpacity: backdropOpacity
                )
            )
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
            let size = (item.text as NSString).size(withAttributes: attrs)
            if cursorX + size.width > maxX {
                if cursorX == origin.x {
                    let style = NSMutableParagraphStyle()
                    style.lineBreakMode = .byTruncatingTail
                    let truncatedAttrs: [NSAttributedString.Key: Any] = [
                        .font: font,
                        .foregroundColor: color,
                        .paragraphStyle: style
                    ]
                    let maxWidth = max(0, maxX - origin.x)
                    (item.text as NSString).draw(
                        in: CGRect(x: origin.x, y: origin.y, width: maxWidth, height: ceil(size.height)),
                        withAttributes: truncatedAttrs
                    )
                }
                break
            }
            (item.text as NSString).draw(at: CGPoint(x: cursorX, y: origin.y), withAttributes: attrs)
            cursorX += size.width + 8
        }
    }
}
#endif
