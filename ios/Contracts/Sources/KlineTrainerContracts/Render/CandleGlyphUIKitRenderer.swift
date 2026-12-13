// Kline Trainer Swift Contracts — K 线 12 种形态 UIKit / CoreGraphics 渲染器
// 所有颜色与透明度均严格派生自 UIChartPalette，严禁硬编码红/绿/固定 RGB。

#if canImport(UIKit)
import CoreGraphics
import UIKit

enum CandleGlyphUIKitRenderer {
    static func draw(
        ctx: CGContext,
        mapper: CoordinateMapper,
        candles: ArraySlice<KLineCandle>,
        palette: UIChartPalette,
        style: CandleGlyphStyle
    ) {
        guard !candles.isEmpty else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }

        switch style {
        case .allSolid, .hollowUpSolidDown, .allHollow, .bodyOnlyNoWick, .heikinAshi:
            drawClassic(ctx: ctx, mapper: mapper, candles: candles, palette: palette, style: style)
        case .ohlcBar:
            drawOHLCBars(ctx: ctx, mapper: mapper, candles: candles, palette: palette)
        case .tightWaterfallBlocks, .roundedCapsule, .dumbbell, .ellipseBubble, .soft3DCylinder, .stepRibbonBlocks:
            drawMinimalGeometric(ctx: ctx, mapper: mapper, candles: candles, palette: palette, style: style)
        }
    }

    private static func drawMinimalGeometric(
        ctx: CGContext,
        mapper: CoordinateMapper,
        candles: ArraySlice<KLineCandle>,
        palette: UIChartPalette,
        style: CandleGlyphStyle
    ) {
        switch style {
        case .tightWaterfallBlocks:
            drawWaterfallBlocks(ctx: ctx, mapper: mapper, candles: candles, palette: palette)
        case .roundedCapsule:
            drawCapsules(ctx: ctx, mapper: mapper, candles: candles, palette: palette)
        case .dumbbell:
            drawDumbbells(ctx: ctx, mapper: mapper, candles: candles, palette: palette)
        case .ellipseBubble:
            drawEllipseBubbles(ctx: ctx, mapper: mapper, candles: candles, palette: palette)
        case .soft3DCylinder:
            drawSoftCylinders(ctx: ctx, mapper: mapper, candles: candles, palette: palette)
        case .stepRibbonBlocks:
            drawStepRibbon(ctx: ctx, mapper: mapper, candles: candles, palette: palette)
        default:
            break
        }
    }

    private static func drawClassic(
        ctx: CGContext,
        mapper: CoordinateMapper,
        candles: ArraySlice<KLineCandle>,
        palette: UIChartPalette,
        style: CandleGlyphStyle
    ) {
        ctx.setLineWidth(MainChartLayout.wickLineWidthPt)
        for glyph in CandleGlyphLayout.classicGlyphs(for: candles, mapper: mapper, style: style) {
            let strokeColor = glyph.isUp ? palette.candleUpStroke : palette.candleDownStroke
            let fillColor = glyph.isUp ? palette.candleUpFill : palette.candleDownFill
            strokeColor.setStroke()
            if let full = glyph.fullWick {
                ctx.move(to: full.start)
                ctx.addLine(to: full.end)
                ctx.strokePath()
            }
            if let upper = glyph.upperWick {
                ctx.move(to: upper.start)
                ctx.addLine(to: upper.end)
                ctx.strokePath()
            }
            if let lower = glyph.lowerWick {
                ctx.move(to: lower.start)
                ctx.addLine(to: lower.end)
                ctx.strokePath()
            }
            drawClassicBody(ctx: ctx, glyph: glyph, strokeColor: strokeColor, fillColor: fillColor)
        }
    }

    private static func drawClassicBody(
        ctx: CGContext,
        glyph: ClassicCandleGlyph,
        strokeColor: UIColor,
        fillColor: UIColor
    ) {
        if glyph.isHollow {
            let insetRect = glyph.bodyRect.insetBy(dx: 0.5, dy: 0.5)
            guard insetRect.width > 0, insetRect.height > 0 else {
                strokeColor.setFill()
                ctx.fill(glyph.bodyRect)
                return
            }
            if fillColor != strokeColor {
                fillColor.setFill()
                ctx.fill(glyph.bodyRect)
            }
            strokeColor.setStroke()
            ctx.setLineWidth(1.0)
            ctx.stroke(insetRect)
            ctx.setLineWidth(MainChartLayout.wickLineWidthPt)
        } else {
            fillColor.setFill()
            ctx.fill(glyph.bodyRect)
        }
    }

    private static func drawOHLCBars(
        ctx: CGContext,
        mapper: CoordinateMapper,
        candles: ArraySlice<KLineCandle>,
        palette: UIChartPalette
    ) {
        ctx.setLineCap(.round)
        for glyph in CandleGlyphLayout.ohlcBarGlyphs(for: candles, mapper: mapper) {
            let color = glyph.isUp ? palette.candleUpStroke : palette.candleDownStroke
            color.setStroke()
            ctx.setLineWidth(glyph.lineWidth)
            ctx.move(to: glyph.spine.start)
            ctx.addLine(to: glyph.spine.end)
            ctx.move(to: glyph.openTick.start)
            ctx.addLine(to: glyph.openTick.end)
            ctx.move(to: glyph.closeTick.start)
            ctx.addLine(to: glyph.closeTick.end)
            ctx.strokePath()
        }
    }

    private static func drawWaterfallBlocks(
        ctx: CGContext,
        mapper: CoordinateMapper,
        candles: ArraySlice<KLineCandle>,
        palette: UIChartPalette
    ) {
        for glyph in CandleGlyphLayout.waterfallBlockGlyphs(for: candles, mapper: mapper) {
            let strokeColor = glyph.isUp ? palette.candleUpStroke : palette.candleDownStroke
            let fillColor = glyph.isUp ? palette.candleUpFill : palette.candleDownFill
            if glyph.isUp && fillColor != strokeColor && glyph.rect.width >= 2.0 {
                fillColor.setFill()
                ctx.fill(glyph.rect)
                strokeColor.setStroke()
                ctx.setLineWidth(1.1)
                ctx.stroke(glyph.rect.insetBy(dx: 0.5, dy: 0.5))
            } else {
                strokeColor.setFill()
                ctx.fill(glyph.rect)
            }
        }
    }

    private static func drawCapsules(
        ctx: CGContext,
        mapper: CoordinateMapper,
        candles: ArraySlice<KLineCandle>,
        palette: UIChartPalette
    ) {
        for glyph in CandleGlyphLayout.capsuleGlyphs(for: candles, mapper: mapper) {
            let strokeColor = glyph.isUp ? palette.candleUpStroke : palette.candleDownStroke
            let fillColor = glyph.isUp ? palette.candleUpFill : palette.candleDownFill
            let outerPath = CGPath(
                roundedRect: glyph.outerRect,
                cornerWidth: glyph.cornerRadius,
                cornerHeight: glyph.cornerRadius,
                transform: nil
            )
            strokeColor.withAlphaComponent(UIChartPalette.candleCapsuleOuterAlpha).setFill()
            ctx.addPath(outerPath)
            ctx.fillPath()

            let innerPath = CGPath(
                roundedRect: glyph.innerRect,
                cornerWidth: glyph.cornerRadius,
                cornerHeight: glyph.cornerRadius,
                transform: nil
            )
            if glyph.isUp && fillColor != strokeColor && glyph.innerRect.width >= 2.0 {
                fillColor.setFill()
                ctx.addPath(innerPath)
                ctx.fillPath()
                strokeColor.setStroke()
                ctx.setLineWidth(1.25)
                ctx.addPath(innerPath)
                ctx.strokePath()
            } else {
                strokeColor.setFill()
                ctx.addPath(innerPath)
                ctx.fillPath()
            }
        }
    }

    private static func drawDumbbells(
        ctx: CGContext,
        mapper: CoordinateMapper,
        candles: ArraySlice<KLineCandle>,
        palette: UIChartPalette
    ) {
        ctx.setLineCap(.round)
        for glyph in CandleGlyphLayout.dumbbellGlyphs(for: candles, mapper: mapper) {
            let strokeColor = glyph.isUp ? palette.candleUpStroke : palette.candleDownStroke
            let fillColor = glyph.isUp ? palette.candleUpFill : palette.candleDownFill

            strokeColor.withAlphaComponent(UIChartPalette.candleDumbbellSpineAlpha).setStroke()
            ctx.setLineWidth(1.0)
            ctx.move(to: glyph.spine.start)
            ctx.addLine(to: glyph.spine.end)
            ctx.strokePath()

            strokeColor.setStroke()
            ctx.setLineWidth(glyph.stemLineWidth)
            ctx.move(to: glyph.stem.start)
            ctx.addLine(to: glyph.stem.end)
            ctx.strokePath()

            let closeRect = CGRect(
                x: glyph.closeCenter.x - glyph.closeRadius,
                y: glyph.closeCenter.y - glyph.closeRadius,
                width: glyph.closeRadius * 2,
                height: glyph.closeRadius * 2
            )
            if glyph.isUp && fillColor != strokeColor {
                fillColor.setFill()
                ctx.fillEllipse(in: closeRect)
                strokeColor.setStroke()
                ctx.setLineWidth(1.4)
                ctx.strokeEllipse(in: closeRect)
            } else {
                strokeColor.setFill()
                ctx.fillEllipse(in: closeRect)
            }

            let openRect = CGRect(
                x: glyph.openCenter.x - glyph.openRadius,
                y: glyph.openCenter.y - glyph.openRadius,
                width: glyph.openRadius * 2,
                height: glyph.openRadius * 2
            )
            strokeColor.setFill()
            ctx.fillEllipse(in: openRect)
        }
    }

    private static func drawEllipseBubbles(
        ctx: CGContext,
        mapper: CoordinateMapper,
        candles: ArraySlice<KLineCandle>,
        palette: UIChartPalette
    ) {
        for glyph in CandleGlyphLayout.ellipseBubbleGlyphs(for: candles, mapper: mapper) {
            let strokeColor = glyph.isUp ? palette.candleUpStroke : palette.candleDownStroke
            let fillColor = glyph.isUp ? palette.candleUpFill : palette.candleDownFill
            if glyph.isUp && fillColor != strokeColor {
                fillColor.setFill()
                ctx.fillEllipse(in: glyph.rect)
                strokeColor.setStroke()
                ctx.setLineWidth(1.2)
                ctx.strokeEllipse(in: glyph.rect)
            } else {
                strokeColor.withAlphaComponent(UIChartPalette.candleEllipseFillAlpha).setFill()
                ctx.fillEllipse(in: glyph.rect)
            }
        }
    }

    private static func drawSoftCylinders(
        ctx: CGContext,
        mapper: CoordinateMapper,
        candles: ArraySlice<KLineCandle>,
        palette: UIChartPalette
    ) {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let upGradient = makeCylinderGradient(
            base: palette.candleUpStroke,
            highlight: palette.candleUpCylinderHighlight,
            colorSpace: colorSpace
        )
        let downGradient = makeCylinderGradient(
            base: palette.candleDownStroke,
            highlight: palette.candleDownCylinderHighlight,
            colorSpace: colorSpace
        )

        for glyph in CandleGlyphLayout.cylinderGlyphs(for: candles, mapper: mapper) {
            let gradient = glyph.isUp ? upGradient : downGradient
            let path = CGPath(
                roundedRect: glyph.rect,
                cornerWidth: glyph.cornerRadius,
                cornerHeight: glyph.cornerRadius,
                transform: nil
            )
            ctx.saveGState()
            ctx.addPath(path)
            ctx.clip()
            if let gradient {
                ctx.drawLinearGradient(
                    gradient,
                    start: CGPoint(x: glyph.rect.minX, y: glyph.rect.midY),
                    end: CGPoint(x: glyph.rect.maxX, y: glyph.rect.midY),
                    options: []
                )
            } else {
                let fallback = glyph.isUp ? palette.candleUpStroke : palette.candleDownStroke
                fallback.setFill()
                ctx.fill(glyph.rect)
            }
            ctx.restoreGState()
        }
    }

    private static func makeCylinderGradient(
        base: UIColor,
        highlight: UIColor,
        colorSpace: CGColorSpace
    ) -> CGGradient? {
        let colors = [base.cgColor, highlight.cgColor, base.cgColor] as CFArray
        let locations: [CGFloat] = [0.0, 0.35, 1.0]
        return CGGradient(colorsSpace: colorSpace, colors: colors, locations: locations)
    }

    private static func drawStepRibbon(
        ctx: CGContext,
        mapper: CoordinateMapper,
        candles: ArraySlice<KLineCandle>,
        palette: UIChartPalette
    ) {
        let layout = CandleGlyphLayout.stepRibbonLayout(for: candles, mapper: mapper)
        for block in layout.blocks {
            let base = block.isUp ? palette.candleUpStroke : palette.candleDownStroke
            let alpha = block.isUp ? UIChartPalette.candleStepUpBlockAlpha : UIChartPalette.candleStepDownBlockAlpha
            base.withAlphaComponent(alpha).setFill()
            ctx.fill(block.rect)
        }
        guard let first = layout.stepPoints.first else { return }
        palette.candleStepLine.setStroke()
        ctx.setLineWidth(1.9)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.move(to: first)
        for point in layout.stepPoints.dropFirst() {
            ctx.addLine(to: point)
        }
        ctx.strokePath()
    }
}
#endif
