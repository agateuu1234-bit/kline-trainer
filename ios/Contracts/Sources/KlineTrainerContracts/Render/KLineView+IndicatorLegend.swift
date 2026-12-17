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

    private func drawMainLegend(
        ctx: CGContext,
        legend: IndicatorLegendData,
        mainFrame: CGRect,
        periodBadgeRect: CGRect?,
        scheme: AppColorScheme
    ) {
        if showsFusedTopBar {
            drawFusedTopBar(ctx: ctx, legend: legend, scheme: scheme)
        }
        guard legend.mainSafeBandHeight >= 14, let row = legend.mainRows.first else { return }

        let clipRect: CGRect = {
            if legend.mainScrollRect.width > 0 && legend.mainScrollRect.height > 0 {
                return legend.mainScrollRect
            }
            if legend.mainHitRect.width > 0 && legend.mainHitRect.height > 0 {
                return legend.mainHitRect
            }
            return mainFrame
        }()
        guard clipRect.width > 0 && clipRect.height > 0 else { return }

        let maxScroll = IndicatorLegendLayout.maxHorizontalScrollOffset(for: legend)
        let scrollOffset = IndicatorLegendLayout.clampedHorizontalScrollOffset(
            horizontalLegendScrollOffset,
            for: legend
        )

        ctx.saveGState()
        applyLegendClip(ctx: ctx, clipRect: clipRect, periodBadgeRect: periodBadgeRect)
        drawHorizontalMainLegendRow(
            items: row.items,
            origin: CGPoint(x: row.frame.minX - scrollOffset, y: row.frame.minY),
            clipRect: clipRect,
            scheme: scheme
        )
        if maxScroll > 0 {
            drawHorizontalEdgeFades(
                ctx: ctx,
                clipRect: clipRect,
                scrollOffset: scrollOffset,
                maxScroll: maxScroll,
                scheme: scheme
            )
        }
        ctx.restoreGState()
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

    private func drawHorizontalMainLegendRow(
        items: [IndicatorLegendItem],
        origin: CGPoint,
        clipRect: CGRect,
        scheme: AppColorScheme
    ) {
        guard !items.isEmpty else { return }
        let skin = renderState.chartSkin
        let font = UIFont.monospacedDigitSystemFont(
            ofSize: isCompactMultiGridLegend ? 8.5 : 10,
            weight: .medium
        )
        let itemGap: CGFloat = isCompactMultiGridLegend ? 4 : 8
        var cursorX = origin.x
        for item in items {
            let color = IndicatorColorPalette.uiColor(
                IndicatorColorPalette.legibleTextRGBA(
                    for: item.resolvedColor(for: scheme, skin: skin),
                    scheme: scheme,
                    skin: skin,
                    minContrast: 4.5,
                    backdropOpacity: 1.0
                )
            )
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
            let size = (item.text as NSString).size(withAttributes: attrs)
            let itemMaxX = cursorX + size.width
            if itemMaxX >= clipRect.minX && cursorX <= clipRect.maxX {
                (item.text as NSString).draw(at: CGPoint(x: cursorX, y: origin.y), withAttributes: attrs)
            }
            cursorX = itemMaxX + itemGap
            if cursorX > clipRect.maxX { break }
        }
    }

    private func drawHorizontalEdgeFades(
        ctx: CGContext,
        clipRect: CGRect,
        scrollOffset: CGFloat,
        maxScroll: CGFloat,
        scheme: AppColorScheme
    ) {
        guard clipRect.width > 16 else { return }
        let palette = currentPalette
        let fadeBase = showsFusedTopBar
            ? blendedColor(foreground: palette.gridLine, alpha: 0.16, over: palette.background)
            : palette.background
        let edgeColor = fadeBase.withAlphaComponent(0.92).cgColor
        let clearColor = fadeBase.withAlphaComponent(0).cgColor
        let space = CGColorSpaceCreateDeviceRGB()

        if scrollOffset > 0.5 {
            let leadWidth = min(8, clipRect.width * 0.2)
            let leadRect = CGRect(x: clipRect.minX, y: clipRect.minY, width: leadWidth, height: clipRect.height)
            if let gradient = CGGradient(colorsSpace: space, colors: [edgeColor, clearColor] as CFArray, locations: [0, 1]) {
                ctx.saveGState()
                ctx.clip(to: leadRect)
                ctx.drawLinearGradient(
                    gradient,
                    start: CGPoint(x: leadRect.minX, y: leadRect.midY),
                    end: CGPoint(x: leadRect.maxX, y: leadRect.midY),
                    options: []
                )
                ctx.restoreGState()
            }
        }
        if scrollOffset < maxScroll - 0.5 {
            let trailWidth = min(12, clipRect.width * 0.25)
            let trailRect = CGRect(x: clipRect.maxX - trailWidth, y: clipRect.minY, width: trailWidth, height: clipRect.height)
            if let gradient = CGGradient(colorsSpace: space, colors: [clearColor, edgeColor] as CFArray, locations: [0, 1]) {
                ctx.saveGState()
                ctx.clip(to: trailRect)
                ctx.drawLinearGradient(
                    gradient,
                    start: CGPoint(x: trailRect.minX, y: trailRect.midY),
                    end: CGPoint(x: trailRect.maxX, y: trailRect.midY),
                    options: []
                )
                ctx.restoreGState()
            }
        }
    }

    private func blendedColor(foreground: UIColor, alpha: CGFloat, over background: UIColor) -> UIColor {
        var fr: CGFloat = 0, fg: CGFloat = 0, fb: CGFloat = 0, fa: CGFloat = 0
        var br: CGFloat = 0, bg: CGFloat = 0, bb: CGFloat = 0, ba: CGFloat = 0
        foreground.getRed(&fr, green: &fg, blue: &fb, alpha: &fa)
        background.getRed(&br, green: &bg, blue: &bb, alpha: &ba)
        let weight = min(max(alpha, 0), 1)
        return UIColor(
            red: br * (1 - weight) + fr * weight,
            green: bg * (1 - weight) + fg * weight,
            blue: bb * (1 - weight) + fb * weight,
            alpha: 1
        )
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
        let skin = renderState.chartSkin
        let font = UIFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium)
        var cursorX = origin.x
        for item in items {
            let color = IndicatorColorPalette.uiColor(
                IndicatorColorPalette.legibleTextRGBA(
                    for: item.resolvedColor(for: scheme, skin: skin),
                    scheme: scheme,
                    skin: skin,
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

    func drawFusedTopBar(
        ctx: CGContext,
        legend: IndicatorLegendData,
        scheme: AppColorScheme
    ) {
        let topBarRect = legend.topBarRect
        guard topBarRect.width > 0, topBarRect.height > 0 else { return }
        let palette = currentPalette
        let hairline = 1.0 / max(1, traitCollection.displayScale)

        drawFusedTopBarChrome(ctx: ctx, topBarRect: topBarRect, palette: palette, hairline: hairline)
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
        let sanitizer = DisplayTextSanitizer(skin: renderState.chartSkin, mode: copySanitizationMode)
        let labelText = renderState.intradayState.map { sanitizer.intradayShortLabel(for: $0.mode) }
            ?? renderState.panel.period.shortLabel
        let pillFont = UIFont.systemFont(
            ofSize: isCompactMultiGridLegend ? 9.5 : 10,
            weight: .semibold
        )
        let pillTextColor: UIColor = isPanelActive ? palette.activePanelAccent : palette.text.withAlphaComponent(0.88)
        let pillAttrs: [NSAttributedString.Key: Any] = [.font: pillFont, .foregroundColor: pillTextColor]
        let textSize = (labelText as NSString).size(withAttributes: pillAttrs)
        let maxPillWidth: CGFloat = isCompactMultiGridLegend ? 36 : 44
        let pillWidth = min(maxPillWidth, max(22, ceil(textSize.width) + (isCompactMultiGridLegend ? 8 : 10)))
        let pillHeight = min(17, max(13, firstRowHeight - 6))
        let pillRect = CGRect(
            x: topBarRect.minX + (isCompactMultiGridLegend ? 4 : 6),
            y: topBarRect.minY + (firstRowHeight - pillHeight) * 0.5,
            width: pillWidth,
            height: pillHeight
        )
        let pillPath = UIBezierPath(roundedRect: pillRect, cornerRadius: 4)
        let fillColor = isPanelActive
            ? palette.activePanelAccent.withAlphaComponent(0.14)
            : palette.gridLine.withAlphaComponent(0.32)
        ctx.saveGState()
        ctx.setFillColor(fillColor.cgColor)
        ctx.addPath(pillPath.cgPath)
        ctx.fillPath()
        if isPanelActive {
            ctx.setStrokeColor(palette.activePanelAccent.withAlphaComponent(0.55).cgColor)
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
        let glyph = paneDisplayMode.isMultiPanel ? "⤢" : "⤡"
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
