// Kline Trainer Swift Contracts — K 线 12 种形态 UIKit / CoreGraphics 渲染器
// 所有颜色与透明度均严格派生自 UIChartPalette，且直接写入目标 ctx（不依赖当前 UIKit context）。

#if canImport(UIKit)
import CoreGraphics
import UIKit

enum CandleGlyphUIKitRenderer {
    struct RenderContext {
        let ctx: CGContext
        let mapper: CoordinateMapper
        let candles: ArraySlice<KLineCandle>
        let palette: UIChartPalette
        let upStroke: CGColor
        let downStroke: CGColor
        let upFill: CGColor
        let fillDiffersUp: Bool

        init(ctx: CGContext, mapper: CoordinateMapper, candles: ArraySlice<KLineCandle>, palette: UIChartPalette) {
            self.ctx = ctx
            self.mapper = mapper
            self.candles = candles
            self.palette = palette
            self.upStroke = palette.candleUpStroke.cgColor
            self.downStroke = palette.candleDownStroke.cgColor
            self.upFill = palette.candleUpFill.cgColor
            self.fillDiffersUp = palette.candleUpFill != palette.candleUpStroke
        }
    }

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
        let rc = RenderContext(ctx: ctx, mapper: mapper, candles: candles, palette: palette)

        switch style {
        case .allSolid, .hollowUpSolidDown, .allHollow, .bodyOnlyNoWick, .heikinAshi:
            drawClassic(rc, style: style)
        case .ohlcBar:
            drawOHLCBars(rc)
        case .tightWaterfallBlocks, .roundedCapsule, .dumbbell, .ellipseBubble, .soft3DCylinder, .stepRibbonBlocks:
            drawMinimalGeometric(rc, style: style)
        case .extremeEnvelope, .openCloseRibbon, .closeLineExtremeDots, .ecgPathLine,
             .statisticalErrorBar, .horizontalDash, .directionalChevron:
            drawNonBarStyles(rc, style: style)
        }
    }

    private static func drawClassic(_ rc: RenderContext, style: CandleGlyphStyle) {
        let ctx = rc.ctx
        let downFill = rc.palette.candleDownFill.cgColor
        let fillDiffersDown = rc.palette.candleDownFill != rc.palette.candleDownStroke

        ctx.setLineWidth(MainChartLayout.wickLineWidthPt)
        CandleGlyphLayout.forEachClassicGlyph(for: rc.candles, mapper: rc.mapper, style: style) { glyph in
            let strokeColor = glyph.isUp ? rc.upStroke : rc.downStroke
            let fillColor = glyph.isUp ? rc.upFill : downFill
            let fillDiffers = glyph.isUp ? rc.fillDiffersUp : fillDiffersDown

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
                hollowDownFill: rc.palette.candleHollowDownFill.cgColor,
                fillDiffersFromStroke: fillDiffers,
                usesMonochrome: rc.palette.usesMonochromeDistinction
            )
        }
    }

    private static func drawClassicBody(
        ctx: CGContext,
        glyph: ClassicCandleGlyph,
        strokeColor: CGColor,
        fillColor: CGColor,
        hollowDownFill: CGColor,
        fillDiffersFromStroke: Bool,
        usesMonochrome: Bool
    ) {
        let insetRect = glyph.bodyRect.insetBy(dx: 0.5, dy: 0.5)
        let hasInsetArea = insetRect.width > 0 && insetRect.height > 0
        if glyph.isHollow {
            guard hasInsetArea else {
                ctx.setFillColor(strokeColor)
                ctx.fill(glyph.bodyRect)
                return
            }
            if usesMonochrome && !glyph.isUp {
                ctx.setFillColor(hollowDownFill)
                ctx.fill(glyph.bodyRect)
                ctx.saveGState()
                ctx.setStrokeColor(strokeColor)
                ctx.setLineWidth(1.0)
                ctx.setLineDash(phase: 0, lengths: [3, 2])
                ctx.stroke(insetRect)
                ctx.restoreGState()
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
            return
        }

        if fillDiffersFromStroke {
            guard hasInsetArea else {
                ctx.setFillColor(strokeColor)
                ctx.fill(glyph.bodyRect)
                return
            }
            ctx.setFillColor(fillColor)
            ctx.fill(glyph.bodyRect)
            ctx.setStrokeColor(strokeColor)
            ctx.setLineWidth(1.0)
            ctx.stroke(insetRect)
            ctx.setLineWidth(MainChartLayout.wickLineWidthPt)
        } else {
            ctx.setFillColor(fillColor)
            ctx.fill(glyph.bodyRect)
        }
    }

    private static func drawOHLCBars(_ rc: RenderContext) {
        let ctx = rc.ctx
        let monochrome = rc.palette.usesMonochromeDistinction
        ctx.setLineCap(.round)
        CandleGlyphLayout.forEachOHLCBarGlyph(for: rc.candles, mapper: rc.mapper) { glyph in
            ctx.setStrokeColor(glyph.isUp ? rc.upStroke : rc.downStroke)
            ctx.setLineWidth(glyph.lineWidth)
            if monochrome {
                ctx.setLineDash(phase: 0, lengths: glyph.isUp ? [] : [3, 2])
            }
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
    static func drawMinimalGeometric(_ rc: RenderContext, style: CandleGlyphStyle) {
        switch style {
        case .tightWaterfallBlocks:
            drawWaterfallBlocks(rc)
        case .roundedCapsule:
            drawCapsules(rc)
        case .dumbbell:
            drawDumbbells(rc)
        case .ellipseBubble:
            drawEllipseBubbles(rc)
        case .soft3DCylinder:
            drawSoftCylinders(rc)
        case .stepRibbonBlocks:
            drawStepRibbon(rc)
        default:
            break
        }
    }

    static func drawWaterfallBlocks(_ rc: RenderContext) {
        let ctx = rc.ctx
        CandleGlyphLayout.forEachWaterfallBlockGlyph(for: rc.candles, mapper: rc.mapper) { glyph in
            let strokeColor = glyph.isUp ? rc.upStroke : rc.downStroke
            if glyph.isUp && rc.fillDiffersUp && glyph.rect.width >= 2.0 {
                ctx.setFillColor(rc.upFill)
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

    private static func drawCapsules(_ rc: RenderContext) {
        let ctx = rc.ctx
        let upOuter = rc.palette.candleUpStroke.withAlphaComponent(UIChartPalette.candleCapsuleOuterAlpha).cgColor
        let downOuter = rc.palette.candleDownStroke.withAlphaComponent(UIChartPalette.candleCapsuleOuterAlpha).cgColor

        CandleGlyphLayout.forEachCapsuleGlyph(for: rc.candles, mapper: rc.mapper) { glyph in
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
            let strokeColor = glyph.isUp ? rc.upStroke : rc.downStroke
            if glyph.isUp && rc.fillDiffersUp && glyph.innerRect.width >= 2.0 {
                ctx.setFillColor(rc.upFill)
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

    private static func drawDumbbells(_ rc: RenderContext) {
        let ctx = rc.ctx
        let upSpine = rc.palette.candleUpStroke.withAlphaComponent(UIChartPalette.candleDumbbellSpineAlpha).cgColor
        let downSpine = rc.palette.candleDownStroke.withAlphaComponent(UIChartPalette.candleDumbbellSpineAlpha).cgColor

        ctx.setLineCap(.round)
        CandleGlyphLayout.forEachDumbbellGlyph(for: rc.candles, mapper: rc.mapper) { glyph in
            let strokeColor = glyph.isUp ? rc.upStroke : rc.downStroke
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
            if glyph.isUp && rc.fillDiffersUp {
                ctx.setFillColor(rc.upFill)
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

    private static func drawEllipseBubbles(_ rc: RenderContext) {
        let ctx = rc.ctx
        let upAlphaFill = rc.palette.candleUpStroke.withAlphaComponent(UIChartPalette.candleEllipseFillAlpha).cgColor
        let downAlphaFill = rc.palette.candleDownStroke.withAlphaComponent(UIChartPalette.candleEllipseFillAlpha).cgColor

        CandleGlyphLayout.forEachEllipseBubbleGlyph(for: rc.candles, mapper: rc.mapper) { glyph in
            if glyph.isUp && rc.fillDiffersUp {
                ctx.setFillColor(rc.upFill)
                ctx.fillEllipse(in: glyph.rect)
                ctx.setStrokeColor(rc.upStroke)
                ctx.setLineWidth(1.2)
                ctx.strokeEllipse(in: glyph.rect)
            } else {
                ctx.setFillColor(glyph.isUp ? upAlphaFill : downAlphaFill)
                ctx.fillEllipse(in: glyph.rect)
            }
        }
    }

    private static func drawSoftCylinders(_ rc: RenderContext) {
        let ctx = rc.ctx
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let upGradient = makeCylinderGradient(
            base: rc.palette.candleUpStroke,
            highlight: rc.palette.candleUpCylinderHighlight,
            colorSpace: colorSpace
        )
        let downGradient = makeCylinderGradient(
            base: rc.palette.candleDownStroke,
            highlight: rc.palette.candleDownCylinderHighlight,
            colorSpace: colorSpace
        )
        let monochrome = rc.palette.usesMonochromeDistinction

        CandleGlyphLayout.forEachCylinderGlyph(for: rc.candles, mapper: rc.mapper) { glyph in
            let path = CGPath(
                roundedRect: glyph.rect,
                cornerWidth: glyph.cornerRadius,
                cornerHeight: glyph.cornerRadius,
                transform: nil
            )
            if monochrome && glyph.isUp {
                ctx.setFillColor(rc.upFill)
                ctx.addPath(path)
                ctx.fillPath()
                ctx.setStrokeColor(rc.upStroke)
                ctx.setLineWidth(1.2)
                ctx.addPath(path)
                ctx.strokePath()
                return
            }
            let gradient = glyph.isUp ? upGradient : downGradient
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
                ctx.setFillColor(glyph.isUp ? rc.upStroke : rc.downStroke)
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

    private static func drawStepRibbon(_ rc: RenderContext) {
        let ctx = rc.ctx
        let upBlockColor = rc.palette.candleUpStroke.withAlphaComponent(UIChartPalette.candleStepUpBlockAlpha).cgColor
        let downBlockColor = rc.palette.candleDownStroke.withAlphaComponent(UIChartPalette.candleStepDownBlockAlpha).cgColor
        let monochrome = rc.palette.usesMonochromeDistinction
        if monochrome {
            drawMonochromeStepRibbon(rc)
            return
        }
        var hasStepPath = false
        let path = CGMutablePath()

        CandleGlyphLayout.forEachStepRibbonItem(for: rc.candles, mapper: rc.mapper) { item in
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
        ctx.setStrokeColor(rc.palette.candleStepLine.cgColor)
        ctx.setLineWidth(1.9)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.addPath(path)
        ctx.strokePath()
    }

    private static func drawMonochromeStepRibbon(_ rc: RenderContext) {
        let ctx = rc.ctx
        let downWash = rc.palette.candleDownFill.withAlphaComponent(UIChartPalette.candleStepDownBlockAlpha).cgColor
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        CandleGlyphLayout.forEachStepRibbonItem(for: rc.candles, mapper: rc.mapper) { item in
            if item.block.isUp {
                ctx.setFillColor(rc.upFill)
                ctx.fill(item.block.rect)
                ctx.setStrokeColor(rc.upStroke)
                ctx.setLineWidth(0.9)
                ctx.setLineDash(phase: 0, lengths: [])
                ctx.stroke(item.block.rect.insetBy(dx: 0.4, dy: 0.4))
            } else {
                ctx.setFillColor(downWash)
                ctx.fill(item.block.rect)
            }
            ctx.setStrokeColor(item.block.isUp ? rc.upStroke : rc.downStroke)
            ctx.setLineWidth(1.9)
            ctx.setLineDash(phase: 0, lengths: item.block.isUp ? [] : [3, 2])
            ctx.move(to: item.stepStart)
            ctx.addLine(to: item.stepEnd)
            ctx.strokePath()
        }
    }
}
#endif
