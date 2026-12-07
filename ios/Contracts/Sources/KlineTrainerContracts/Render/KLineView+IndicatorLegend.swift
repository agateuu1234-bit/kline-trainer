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
        let hit = legend.mainHitRect
        if legend.isMainExpanded, hit.width > 0, hit.height > 0 {
            drawExpandedBackdrop(ctx: ctx, hit: hit, scheme: scheme)
        }
        if showsFusedTopBar {
            drawFusedTopBar(ctx: ctx, legend: legend, scheme: scheme, isExpanded: legend.isMainExpanded)
        }
        guard legend.mainSafeBandHeight >= 14, !legend.mainRows.isEmpty else { return }

        let maxScroll = IndicatorLegendLayout.maxExpandedScrollOffset(for: legend)
        let scrollOffset = legend.isMainExpanded
            ? min(max(0, expandedLegendScrollOffset), maxScroll)
            : 0
        let clipRect = (hit.width > 0 && hit.height > 0) ? hit : mainFrame
        guard clipRect.width > 0 && clipRect.height > 0 else { return }

        ctx.saveGState()
        applyLegendClip(ctx: ctx, clipRect: clipRect, periodBadgeRect: periodBadgeRect)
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

    private func drawExpandedBackdrop(ctx: CGContext, hit: CGRect, scheme: AppColorScheme) {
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

    private func applyLegendClip(ctx: CGContext, clipRect: CGRect, periodBadgeRect: CGRect?) {
        if let badge = periodBadgeRect, badge.width > 0, badge.height > 0 {
            let excluded = badge.insetBy(dx: -2, dy: -2)
            if excluded.intersects(clipRect) {
                let clipPath = UIBezierPath(rect: clipRect)
                clipPath.append(UIBezierPath(rect: excluded))
                ctx.addPath(clipPath.cgPath)
                ctx.clip(using: .evenOdd)
                return
            }
        }
        ctx.clip(to: clipRect)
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

    private func drawFusedTopBar(
        ctx: CGContext,
        legend: IndicatorLegendData,
        scheme: AppColorScheme,
        isExpanded: Bool
    ) {
        let topBarRect = legend.topBarRect
        guard topBarRect.width > 0, topBarRect.height > 0 else { return }
        let palette = UIChartPalette.forScheme(scheme)
        let hairline = 1.0 / max(1, traitCollection.displayScale)

        if !isExpanded {
            drawFusedTopBarChrome(ctx: ctx, topBarRect: topBarRect, palette: palette, hairline: hairline)
        }
        drawFusedPeriodPill(ctx: ctx, topBarRect: topBarRect, palette: palette, hairline: hairline)
        drawFusedToggleIcon(ctx: ctx, toggleRect: legend.toggleIconRect, palette: palette)
    }

    private func drawFusedTopBarChrome(
        ctx: CGContext,
        topBarRect: CGRect,
        palette: UIChartPalette,
        hairline: CGFloat
    ) {
        ctx.saveGState()
        ctx.setFillColor(palette.gridLine.withAlphaComponent(0.16).cgColor)
        ctx.fill(topBarRect)
        ctx.setStrokeColor(palette.gridLine.withAlphaComponent(0.55).cgColor)
        ctx.setLineWidth(hairline)
        let lineY = topBarRect.maxY - hairline * 0.5
        ctx.move(to: CGPoint(x: topBarRect.minX, y: lineY))
        ctx.addLine(to: CGPoint(x: topBarRect.maxX, y: lineY))
        ctx.strokePath()
        ctx.restoreGState()
    }

    private func drawFusedPeriodPill(
        ctx: CGContext,
        topBarRect: CGRect,
        palette: UIChartPalette,
        hairline: CGFloat
    ) {
        let firstRowHeight = min(24, topBarRect.height)
        let labelText = renderState.panel.period.shortLabel
        let pillFont = UIFont.systemFont(ofSize: 10, weight: .semibold)
        let pillTextColor: UIColor = isPanelActive ? .systemRed : palette.text.withAlphaComponent(0.88)
        let pillAttrs: [NSAttributedString.Key: Any] = [.font: pillFont, .foregroundColor: pillTextColor]
        let textSize = (labelText as NSString).size(withAttributes: pillAttrs)
        let pillWidth = min(44, max(24, ceil(textSize.width) + 10))
        let pillHeight = min(17, max(13, firstRowHeight - 6))
        let pillRect = CGRect(
            x: topBarRect.minX + 6,
            y: topBarRect.minY + (firstRowHeight - pillHeight) * 0.5,
            width: pillWidth,
            height: pillHeight
        )
        let pillPath = UIBezierPath(roundedRect: pillRect, cornerRadius: 4)
        let fillColor = isPanelActive
            ? UIColor.systemRed.withAlphaComponent(0.14)
            : palette.gridLine.withAlphaComponent(0.32)
        ctx.saveGState()
        ctx.setFillColor(fillColor.cgColor)
        ctx.addPath(pillPath.cgPath)
        ctx.fillPath()
        if isPanelActive {
            ctx.setStrokeColor(UIColor.systemRed.withAlphaComponent(0.55).cgColor)
            ctx.setLineWidth(hairline)
            ctx.addPath(pillPath.cgPath)
            ctx.strokePath()
        }
        ctx.restoreGState()

        let textOrigin = CGPoint(
            x: pillRect.midX - textSize.width * 0.5,
            y: pillRect.midY - textSize.height * 0.5
        )
        (labelText as NSString).draw(at: textOrigin, withAttributes: pillAttrs)
    }

    private func drawFusedToggleIcon(ctx: CGContext, toggleRect: CGRect, palette: UIChartPalette) {
        guard toggleRect.width > 0, toggleRect.height > 0 else { return }
        let glyph = (paneDisplayMode == .dual) ? "⤢" : "⤡"
        let glyphFont = UIFont.systemFont(ofSize: 13, weight: .medium)
        let glyphAttrs: [NSAttributedString.Key: Any] = [
            .font: glyphFont,
            .foregroundColor: palette.text.withAlphaComponent(0.75)
        ]
        let glyphSize = (glyph as NSString).size(withAttributes: glyphAttrs)
        let glyphOrigin = CGPoint(
            x: toggleRect.midX - glyphSize.width * 0.5,
            y: toggleRect.midY - glyphSize.height * 0.5
        )
        (glyph as NSString).draw(at: glyphOrigin, withAttributes: glyphAttrs)
    }
}
#endif
