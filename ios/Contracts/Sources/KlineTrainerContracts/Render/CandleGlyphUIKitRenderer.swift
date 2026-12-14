// Kline Trainer Swift Contracts — K 线 12 种形态 UIKit / CoreGraphics 渲染器
// 所有颜色与透明度均严格派生自 UIChartPalette，且直接写入目标 ctx（不依赖当前 UIKit context）。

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

    private static func drawClassic(
        ctx: CGContext,
        mapper: CoordinateMapper,
        candles: ArraySlice<KLineCandle>,
        palette: UIChartPalette,
        style: CandleGlyphStyle
    ) {
        let upStroke = palette.candleUpStroke.cgColor
        let downStroke = palette.candleDownStroke.cgColor
        let upFill = palette.candleUpFill.cgColor
        let downFill = palette.candleDownFill.cgColor
        let fillDiffersUp = palette.candleUpFill != palette.candleUpStroke
        let fillDiffersDown = palette.candleDownFill != palette.candleDownStroke

        ctx.setLineWidth(MainChartLayout.wickLineWidthPt)
        CandleGlyphLayout.forEachClassicGlyph(for: candles, mapper: mapper, style: style) { glyph in
            let strokeColor = glyph.isUp ? upStroke : downStroke
            let fillColor = glyph.isUp ? upFill : downFill
            let fillDiffers = glyph.isUp ? fillDiffersUp : fillDiffersDown

            if let full = glyph.fullWick {
                ctx.setStrokeColor(strokeColor)
                ctx.move(to: full.start)
                ctx.addLine(to: full.end)
                ctx.strokePath()
            }
            if let upper = glyph.upperWick {
                ctx.setStrokeColor(strokeColor)
                ctx.move(to: upper.start)
                ctx.addLine(to: upper.end)
                ctx.strokePath()
            }
            if let lower = glyph.lowerWick {
                ctx.setStrokeColor(strokeColor)
                ctx.move(to: lower.start)
                ctx.addLine(to: lower.end)
                ctx.strokePath()
            }
            drawClassicBody(
                ctx: ctx,
                glyph: glyph,
                strokeColor: strokeColor,
                fillColor: fillColor,
                fillDiffersFromStroke: fillDiffers
            )
        }
    }

    private static func drawClassicBody(
        ctx: CGContext,
        glyph: ClassicCandleGlyph,
        strokeColor: CGColor,
        fillColor: CGColor,
        fillDiffersFromStroke: Bool
    ) {
        if glyph.isHollow {
            let insetRect = glyph.bodyRect.insetBy(dx: 0.5, dy: 0.5)
            guard insetRect.width > 0, insetRect.height > 0 else {
                ctx.setFillColor(strokeColor)
                ctx.fill(glyph.bodyRect)
                return
            }
            if fillDiffersFromStroke {
                ctx.setFillColor(fillColor)
                ctx.fill(glyph.bodyRect)
            }
            ctx.setStrokeColor(strokeColor)
            ctx.setLineWidth(1.0)
            ctx.stroke(insetRect)
            ctx.setLineWidth(MainChartLayout.wickLineWidthPt)
        } else {
            ctx.setFillColor(fillColor)
            ctx.fill(glyph.bodyRect)
        }
    }

    private static func drawOHLCBars(
        ctx: CGContext,
        mapper: CoordinateMapper,
        candles: ArraySlice<KLineCandle>,
        palette: UIChartPalette
    ) {
        let upStroke = palette.candleUpStroke.cgColor
        let downStroke = palette.candleDownStroke.cgColor
        ctx.setLineCap(.round)
        CandleGlyphLayout.forEachOHLCBarGlyph(for: candles, mapper: mapper) { glyph in
            ctx.setStrokeColor(glyph.isUp ? upStroke : downStroke)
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
}

// MARK: - 极简去特征几何绘制

private extension CandleGlyphUIKitRenderer {
    static func drawMinimalGeometric(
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

    static func drawWaterfallBlocks(
        ctx: CGContext,
        mapper: CoordinateMapper,
        candles: ArraySlice<KLineCandle>,
        palette: UIChartPalette
    ) {
        let upStroke = palette.candleUpStroke.cgColor
        let downStroke = palette.candleDownStroke.cgColor
        let upFill = palette.candleUpFill.cgColor
        let fillDiffersUp = palette.candleUpFill != palette.candleUpStroke

        CandleGlyphLayout.forEachWaterfallBlockGlyph(for: candles, mapper: mapper) { glyph in
            let strokeColor = glyph.isUp ? upStroke : downStroke
            if glyph.isUp && fillDiffersUp && glyph.rect.width >= 2.0 {
                ctx.setFillColor(upFill)
                ctx.fill(glyph.rect)
                ctx.setStrokeColor(strokeColor)
                ctx.setLineWidth(1.1)
                ctx.stroke(glyph.rect.insetBy(dx: 0.5, dy: 0.5))
            } else {
                ctx.setFillColor(strokeColor)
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
        let upStroke = palette.candleUpStroke.cgColor
        let downStroke = palette.candleDownStroke.cgColor
        let upFill = palette.candleUpFill.cgColor
        let upOuter = palette.candleUpStroke.withAlphaComponent(UIChartPalette.candleCapsuleOuterAlpha).cgColor
        let downOuter = palette.candleDownStroke.withAlphaComponent(UIChartPalette.candleCapsuleOuterAlpha).cgColor
        let fillDiffersUp = palette.candleUpFill != palette.candleUpStroke

        CandleGlyphLayout.forEachCapsuleGlyph(for: candles, mapper: mapper) { glyph in
            ctx.setFillColor(glyph.isUp ? upOuter : downOuter)
            let outerPath = CGPath(
                roundedRect: glyph.outerRect,
                cornerWidth: glyph.cornerRadius,
                cornerHeight: glyph.cornerRadius,
                transform: nil
            )
            ctx.addPath(outerPath)
            ctx.fillPath()

            let innerPath = CGPath(
                roundedRect: glyph.innerRect,
                cornerWidth: glyph.cornerRadius,
                cornerHeight: glyph.cornerRadius,
                transform: nil
            )
            let strokeColor = glyph.isUp ? upStroke : downStroke
            if glyph.isUp && fillDiffersUp && glyph.innerRect.width >= 2.0 {
                ctx.setFillColor(upFill)
                ctx.addPath(innerPath)
                ctx.fillPath()
                ctx.setStrokeColor(strokeColor)
                ctx.setLineWidth(1.25)
                ctx.addPath(innerPath)
                ctx.strokePath()
            } else {
                ctx.setFillColor(strokeColor)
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
        let upStroke = palette.candleUpStroke.cgColor
        let downStroke = palette.candleDownStroke.cgColor
        let upFill = palette.candleUpFill.cgColor
        let upSpine = palette.candleUpStroke.withAlphaComponent(UIChartPalette.candleDumbbellSpineAlpha).cgColor
        let downSpine = palette.candleDownStroke.withAlphaComponent(UIChartPalette.candleDumbbellSpineAlpha).cgColor
        let fillDiffersUp = palette.candleUpFill != palette.candleUpStroke

        ctx.setLineCap(.round)
        CandleGlyphLayout.forEachDumbbellGlyph(for: candles, mapper: mapper) { glyph in
            let strokeColor = glyph.isUp ? upStroke : downStroke
            ctx.setStrokeColor(glyph.isUp ? upSpine : downSpine)
            ctx.setLineWidth(1.0)
            ctx.move(to: glyph.spine.start)
            ctx.addLine(to: glyph.spine.end)
            ctx.strokePath()

            ctx.setStrokeColor(strokeColor)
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
            if glyph.isUp && fillDiffersUp {
                ctx.setFillColor(upFill)
                ctx.fillEllipse(in: closeRect)
                ctx.setStrokeColor(strokeColor)
                ctx.setLineWidth(1.4)
                ctx.strokeEllipse(in: closeRect)
            } else {
                ctx.setFillColor(strokeColor)
                ctx.fillEllipse(in: closeRect)
            }

            let openRect = CGRect(
                x: glyph.openCenter.x - glyph.openRadius,
                y: glyph.openCenter.y - glyph.openRadius,
                width: glyph.openRadius * 2,
                height: glyph.openRadius * 2
            )
            ctx.setFillColor(strokeColor)
            ctx.fillEllipse(in: openRect)
        }
    }

    private static func drawEllipseBubbles(
        ctx: CGContext,
        mapper: CoordinateMapper,
        candles: ArraySlice<KLineCandle>,
        palette: UIChartPalette
    ) {
        let upStroke = palette.candleUpStroke.cgColor
        let upFill = palette.candleUpFill.cgColor
        let upAlphaFill = palette.candleUpStroke.withAlphaComponent(UIChartPalette.candleEllipseFillAlpha).cgColor
        let downAlphaFill = palette.candleDownStroke.withAlphaComponent(UIChartPalette.candleEllipseFillAlpha).cgColor
        let fillDiffersUp = palette.candleUpFill != palette.candleUpStroke

        CandleGlyphLayout.forEachEllipseBubbleGlyph(for: candles, mapper: mapper) { glyph in
            if glyph.isUp && fillDiffersUp {
                ctx.setFillColor(upFill)
                ctx.fillEllipse(in: glyph.rect)
                ctx.setStrokeColor(upStroke)
                ctx.setLineWidth(1.2)
                ctx.strokeEllipse(in: glyph.rect)
            } else {
                ctx.setFillColor(glyph.isUp ? upAlphaFill : downAlphaFill)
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
        let upFallback = palette.candleUpStroke.cgColor
        let downFallback = palette.candleDownStroke.cgColor

        CandleGlyphLayout.forEachCylinderGlyph(for: candles, mapper: mapper) { glyph in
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
                ctx.setFillColor(glyph.isUp ? upFallback : downFallback)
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
        let upBlockColor = palette.candleUpStroke.withAlphaComponent(UIChartPalette.candleStepUpBlockAlpha).cgColor
        let downBlockColor = palette.candleDownStroke.withAlphaComponent(UIChartPalette.candleStepDownBlockAlpha).cgColor
        var hasStepPath = false
        let path = CGMutablePath()

        CandleGlyphLayout.forEachStepRibbonItem(for: candles, mapper: mapper) { item in
            ctx.setFillColor(item.block.isUp ? upBlockColor : downBlockColor)
            ctx.fill(item.block.rect)
            if item.startsNewRun {
                path.move(to: item.stepStart)
            } else {
                path.addLine(to: item.stepStart)
            }
            path.addLine(to: item.stepEnd)
            hasStepPath = true
        }

        guard hasStepPath else { return }
        ctx.setStrokeColor(palette.candleStepLine.cgColor)
        ctx.setLineWidth(1.9)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.addPath(path)
        ctx.strokePath()
    }
}
#endif
