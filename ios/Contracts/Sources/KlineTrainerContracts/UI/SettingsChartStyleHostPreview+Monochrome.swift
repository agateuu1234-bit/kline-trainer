// ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsChartStyleHostPreview+Monochrome.swift
// WP-A2：HostCandleGlyphPreviewCanvas 的 19 种主图形态皮肤化 / 墨水屏单色区分支与极简流线绘制。

import SwiftUI

extension HostCandleGlyphPreviewCanvas {
    func drawClassicWithSkin(
        in context: inout GraphicsContext,
        candles: ArraySlice<KLineCandle>,
        mapper: CoordinateMapper,
        palette: AppPalette
    ) {
        let tokens = palette.skinTokens.candles
        let paperFill = swiftUIColor(palette.background)
        let downDashed = StrokeStyle(lineWidth: 1.0, dash: [3, 2])
        CandleGlyphLayout.forEachClassicGlyph(for: candles, mapper: mapper, style: style) { glyph in
            let strokeCol = swiftUIColor(glyph.isUp ? tokens.upStroke : tokens.downStroke)
            let isMonoAllHollowDown = tokens.usesMonochromeDistinction && style == .allHollow && !glyph.isUp
            let wickStyle = isMonoAllHollowDown ? downDashed : StrokeStyle(lineWidth: 1.0)
            for seg in [glyph.fullWick, glyph.upperWick, glyph.lowerWick].compactMap({ $0 }) {
                context.stroke(linePath(from: seg.start, to: seg.end), with: .color(strokeCol), style: wickStyle)
            }
            if glyph.isHollow {
                if isMonoAllHollowDown {
                    context.fill(Path(glyph.bodyRect), with: .color(swiftUIColor(tokens.hollowDownFill)))
                    context.stroke(Path(glyph.bodyRect.insetBy(dx: 0.5, dy: 0.5)), with: .color(strokeCol), style: downDashed)
                } else {
                    if tokens.usesMonochromeDistinction {
                        context.fill(Path(glyph.bodyRect), with: .color(paperFill))
                    }
                    context.stroke(Path(glyph.bodyRect.insetBy(dx: 0.5, dy: 0.5)), with: .color(strokeCol), lineWidth: 1.0)
                }
            } else {
                let fillCol = swiftUIColor(glyph.isUp ? tokens.upFill : tokens.downFill)
                context.fill(Path(glyph.bodyRect), with: .color(fillCol))
            }
        }
    }

    func drawOHLCWithSkin(
        in context: inout GraphicsContext, candles: ArraySlice<KLineCandle>, mapper: CoordinateMapper, palette: AppPalette
    ) {
        let up = swiftUIColor(palette.candleUp), down = swiftUIColor(palette.candleDown)
        let mono = palette.skinTokens.candles.usesMonochromeDistinction
        CandleGlyphLayout.forEachOHLCBarGlyph(for: candles, mapper: mapper) { glyph in
            var path = Path()
            for seg in [glyph.spine, glyph.openTick, glyph.closeTick] {
                path.move(to: seg.start)
                path.addLine(to: seg.end)
            }
            let style = StrokeStyle(lineWidth: glyph.lineWidth, dash: (mono && !glyph.isUp) ? [3, 2] : [])
            context.stroke(path, with: .color(glyph.isUp ? up : down), style: style)
        }
    }

    func drawWaterfallWithSkin(
        in context: inout GraphicsContext, candles: ArraySlice<KLineCandle>, mapper: CoordinateMapper, palette: AppPalette
    ) {
        let up = swiftUIColor(palette.candleUp), down = swiftUIColor(palette.candleDown)
        let mono = palette.skinTokens.candles.usesMonochromeDistinction
        let paperFill = swiftUIColor(palette.background)
        CandleGlyphLayout.forEachWaterfallBlockGlyph(for: candles, mapper: mapper) { glyph in
            if mono && glyph.isUp {
                context.fill(Path(glyph.rect), with: .color(paperFill))
                context.stroke(Path(glyph.rect.insetBy(dx: 0.5, dy: 0.5)), with: .color(up), lineWidth: 1.0)
            } else {
                context.fill(Path(glyph.rect), with: .color(glyph.isUp ? up : down))
            }
        }
    }

    func drawCapsulesWithSkin(
        in context: inout GraphicsContext, candles: ArraySlice<KLineCandle>, mapper: CoordinateMapper, palette: AppPalette
    ) {
        let up = swiftUIColor(palette.candleUp), down = swiftUIColor(palette.candleDown)
        let upOuter = swiftUIColor(palette.candleUp, alphaScale: CandleGlyphAlpha.capsuleOuter)
        let downOuter = swiftUIColor(palette.candleDown, alphaScale: CandleGlyphAlpha.capsuleOuter)
        let mono = palette.skinTokens.candles.usesMonochromeDistinction
        let paperFill = swiftUIColor(palette.background)
        CandleGlyphLayout.forEachCapsuleGlyph(for: candles, mapper: mapper) { glyph in
            let outer = Path(roundedRect: glyph.outerRect, cornerRadius: glyph.cornerRadius)
            let inner = Path(roundedRect: glyph.innerRect, cornerRadius: glyph.cornerRadius)
            if mono && glyph.isUp {
                context.stroke(outer, with: .color(up), style: StrokeStyle(lineWidth: 0.9, dash: [2, 1.5]))
                context.fill(inner, with: .color(paperFill))
                context.stroke(inner, with: .color(up), lineWidth: 1.1)
            } else {
                context.fill(outer, with: .color(glyph.isUp ? upOuter : downOuter))
                context.fill(inner, with: .color(glyph.isUp ? up : down))
            }
        }
    }

    func drawDumbbellsWithSkin(
        in context: inout GraphicsContext, candles: ArraySlice<KLineCandle>, mapper: CoordinateMapper, palette: AppPalette
    ) {
        let up = swiftUIColor(palette.candleUp), down = swiftUIColor(palette.candleDown)
        let mono = palette.skinTokens.candles.usesMonochromeDistinction
        let paperFill = swiftUIColor(palette.background)
        CandleGlyphLayout.forEachDumbbellGlyph(for: candles, mapper: mapper) { glyph in
            let col = glyph.isUp ? up : down
            context.stroke(linePath(from: glyph.spine.start, to: glyph.spine.end),
                           with: .color(col.opacity(CandleGlyphAlpha.dumbbellSpine)), lineWidth: 1.0)
            let stem = linePath(from: glyph.stem.start, to: glyph.stem.end)
            let dashPattern: [CGFloat] = (mono && !glyph.isUp) ? [3, 2] : []
            context.stroke(stem, with: .color(col), style: StrokeStyle(lineWidth: glyph.stemLineWidth, dash: dashPattern))
            let closePath = Path(ellipseIn: circleRect(center: glyph.closeCenter, radius: glyph.closeRadius))
            let openPath = Path(ellipseIn: circleRect(center: glyph.openCenter, radius: glyph.openRadius))
            if mono && glyph.isUp {
                context.fill(closePath, with: .color(paperFill))
                context.stroke(closePath, with: .color(col), lineWidth: 1.0)
                context.fill(openPath, with: .color(paperFill))
                context.stroke(openPath, with: .color(col), lineWidth: 1.0)
            } else {
                context.fill(closePath, with: .color(col))
                context.fill(openPath, with: .color(col))
            }
        }
    }

    func drawEllipsesWithSkin(
        in context: inout GraphicsContext, candles: ArraySlice<KLineCandle>, mapper: CoordinateMapper, palette: AppPalette
    ) {
        let up = swiftUIColor(palette.candleUp, alphaScale: CandleGlyphAlpha.ellipseFill)
        let down = swiftUIColor(palette.candleDown, alphaScale: CandleGlyphAlpha.ellipseFill)
        let upStroke = swiftUIColor(palette.candleUp)
        let mono = palette.skinTokens.candles.usesMonochromeDistinction
        let paperFill = swiftUIColor(palette.background)
        CandleGlyphLayout.forEachEllipseBubbleGlyph(for: candles, mapper: mapper) { glyph in
            let path = Path(ellipseIn: glyph.rect)
            if mono && glyph.isUp {
                context.fill(path, with: .color(paperFill))
                context.stroke(path, with: .color(upStroke), lineWidth: 1.1)
            } else {
                context.fill(path, with: .color(glyph.isUp ? up : down))
            }
        }
    }

    func drawCylindersWithSkin(
        in context: inout GraphicsContext, candles: ArraySlice<KLineCandle>, mapper: CoordinateMapper, palette: AppPalette
    ) {
        let up = swiftUIColor(palette.candleUp), down = swiftUIColor(palette.candleDown)
        let mono = palette.skinTokens.candles.usesMonochromeDistinction
        let paperFill = swiftUIColor(palette.background)
        CandleGlyphLayout.forEachCylinderGlyph(for: candles, mapper: mapper) { glyph in
            let path = Path(roundedRect: glyph.rect, cornerRadius: glyph.cornerRadius)
            if mono && glyph.isUp {
                context.fill(path, with: .color(paperFill))
                context.stroke(path, with: .color(up), lineWidth: 1.1)
            } else {
                context.fill(path, with: .color(glyph.isUp ? up : down))
            }
        }
    }

    func drawStepRibbonWithSkin(
        in context: inout GraphicsContext, candles: ArraySlice<KLineCandle>, mapper: CoordinateMapper, palette: AppPalette
    ) {
        let upBlock = swiftUIColor(palette.candleUp, alphaScale: CandleGlyphAlpha.stepUpBlock)
        let downBlock = swiftUIColor(palette.candleDown, alphaScale: CandleGlyphAlpha.stepDownBlock)
        let upStroke = swiftUIColor(palette.candleUp)
        let mono = palette.skinTokens.candles.usesMonochromeDistinction
        var stepPath = Path()
        CandleGlyphLayout.forEachStepRibbonItem(for: candles, mapper: mapper) { item in
            let path = Path(item.block.rect)
            if mono && item.block.isUp {
                context.stroke(path, with: .color(upStroke.opacity(0.6)), lineWidth: 0.9)
            } else {
                context.fill(path, with: .color(item.block.isUp ? upBlock : downBlock))
            }
            if item.startsNewRun { stepPath.move(to: item.stepStart) } else { stepPath.addLine(to: item.stepStart) }
            stepPath.addLine(to: item.stepEnd)
        }
        context.stroke(stepPath, with: .color(swiftUIColor(palette.candleStepLine)), lineWidth: 1.9)
    }

    func drawExtremeEnvelopeWithSkin(
        in context: inout GraphicsContext, candles: ArraySlice<KLineCandle>, mapper: CoordinateMapper, palette: AppPalette
    ) {
        let up = swiftUIColor(palette.candleUp), down = swiftUIColor(palette.candleDown)
        let stroke = swiftUIColor(palette.candleEnvelopeStroke)
        let mono = palette.skinTokens.candles.usesMonochromeDistinction
        for run in CandleGlyphLayout.extremeEnvelopeRuns(for: candles, mapper: mapper) {
            if let single = run.samples.first, run.samples.count == 1 {
                let top = CGPoint(x: single.centerX, y: single.yHigh), bot = CGPoint(x: single.centerX, y: single.yLow)
                context.stroke(linePath(from: top, to: bot), with: .color(stroke), lineWidth: 1.5)
                let closeDot = Path(ellipseIn: circleRect(center: CGPoint(x: single.centerX, y: single.yClose), radius: 2.0))
                context.fill(closeDot, with: .color(up))
                continue
            }
            let upper = run.samples.map { CGPoint(x: $0.centerX, y: $0.yHigh) }
            let lower = run.samples.reversed().map { CGPoint(x: $0.centerX, y: $0.yLow) }
            fillPoly(upper + lower, in: &context, color: swiftUIColor(palette.candleEnvelopeFill))
            for idx in 1..<run.samples.count {
                let prev = run.samples[idx - 1], cur = run.samples[idx]
                let line = linePath(from: CGPoint(x: prev.centerX, y: prev.yClose), to: CGPoint(x: cur.centerX, y: cur.yClose))
                let style = StrokeStyle(lineWidth: 1.9, dash: (mono && !cur.isUpFromPrevious) ? [3, 2] : [])
                context.stroke(line, with: .color(cur.isUpFromPrevious ? up : down), style: style)
            }
        }
    }

    func drawOpenCloseRibbonWithSkin(
        in context: inout GraphicsContext, candles: ArraySlice<KLineCandle>, mapper: CoordinateMapper, palette: AppPalette
    ) {
        let up = swiftUIColor(palette.candleUp), down = swiftUIColor(palette.candleDown)
        let openColor = swiftUIColor(palette.candleOpenReference), dotColor = swiftUIColor(palette.candleSubtleDot)
        let mono = palette.skinTokens.candles.usesMonochromeDistinction
        for run in CandleGlyphLayout.openCloseRibbonRuns(for: candles, mapper: mapper) {
            for sample in run.samples {
                let hDot = Path(ellipseIn: circleRect(center: CGPoint(x: sample.centerX, y: sample.yHigh), radius: sample.extremeDotRadius))
                let lDot = Path(ellipseIn: circleRect(center: CGPoint(x: sample.centerX, y: sample.yLow), radius: sample.extremeDotRadius))
                context.fill(hDot, with: .color(dotColor))
                context.fill(lDot, with: .color(dotColor))
            }
            for idx in 1..<run.samples.count {
                let s0 = run.samples[idx - 1], s1 = run.samples[idx], fg = s1.isUp ? up : down
                let poly = [
                    CGPoint(x: s0.centerX, y: s0.yOpen), CGPoint(x: s1.centerX, y: s1.yOpen),
                    CGPoint(x: s1.centerX, y: s1.yClose), CGPoint(x: s0.centerX, y: s0.yClose)
                ]
                fillPoly(poly, in: &context, color: fg.opacity(CandleGlyphAlpha.ribbonFill))
                let openLine = linePath(from: CGPoint(x: s0.centerX, y: s0.yOpen), to: CGPoint(x: s1.centerX, y: s1.yOpen))
                context.stroke(openLine, with: .color(openColor), style: StrokeStyle(lineWidth: 1.1, dash: [3, 3]))
                let closeLine = linePath(from: CGPoint(x: s0.centerX, y: s0.yClose), to: CGPoint(x: s1.centerX, y: s1.yClose))
                context.stroke(closeLine, with: .color(fg), style: StrokeStyle(lineWidth: 1.8, dash: (mono && !s1.isUp) ? [3, 2] : []))
            }
        }
    }

    func drawCloseLineExtremeDotsWithSkin(
        in context: inout GraphicsContext, candles: ArraySlice<KLineCandle>, mapper: CoordinateMapper, palette: AppPalette
    ) {
        let up = swiftUIColor(palette.candleUp), down = swiftUIColor(palette.candleDown)
        let mono = palette.skinTokens.candles.usesMonochromeDistinction
        for run in CandleGlyphLayout.closeLineExtremeDotRuns(for: candles, mapper: mapper) {
            for sample in run.samples {
                let col = (sample.isBarUp ? up : down).opacity(CandleGlyphAlpha.extremeScatterDot)
                let highDot = Path(ellipseIn: circleRect(center: CGPoint(x: sample.centerX, y: sample.yHigh), radius: sample.dotRadius))
                let lowDot = Path(ellipseIn: circleRect(center: CGPoint(x: sample.centerX, y: sample.yLow), radius: sample.dotRadius))
                context.fill(highDot, with: .color(col))
                context.fill(lowDot, with: .color(col))
            }
            for idx in 1..<run.samples.count {
                let prev = run.samples[idx - 1], cur = run.samples[idx]
                let line = linePath(from: CGPoint(x: prev.centerX, y: prev.yClose), to: CGPoint(x: cur.centerX, y: cur.yClose))
                let style = StrokeStyle(lineWidth: 1.85, dash: (mono && !cur.isUpFromPrevious) ? [3, 2] : [])
                context.stroke(line, with: .color(cur.isUpFromPrevious ? up : down), style: style)
            }
        }
    }

    func drawECGPathLineWithSkin(
        in context: inout GraphicsContext, candles: ArraySlice<KLineCandle>, mapper: CoordinateMapper, palette: AppPalette
    ) {
        let up = swiftUIColor(palette.candleUp), down = swiftUIColor(palette.candleDown)
        let mono = palette.skinTokens.candles.usesMonochromeDistinction
        CandleGlyphLayout.forEachECGPathBar(for: candles, mapper: mapper) { bar in
            var path = Path()
            if let prev = bar.previousCloseEnd {
                path.move(to: prev)
                path.addLine(to: bar.openPoint)
            } else {
                path.move(to: bar.openPoint)
            }
            path.addLine(to: bar.firstExtremePoint)
            path.addLine(to: bar.secondExtremePoint)
            path.addLine(to: bar.closePoint)
            let style = StrokeStyle(lineWidth: 1.35, dash: (mono && !bar.isUp) ? [3, 2] : [])
            context.stroke(path, with: .color(bar.isUp ? up : down), style: style)
        }
    }

    func drawStatisticalErrorBarsWithSkin(
        in context: inout GraphicsContext, candles: ArraySlice<KLineCandle>, mapper: CoordinateMapper, palette: AppPalette
    ) {
        let up = swiftUIColor(palette.candleUp), down = swiftUIColor(palette.candleDown)
        let bg = swiftUIColor(palette.background)
        let mono = palette.skinTokens.candles.usesMonochromeDistinction
        CandleGlyphLayout.forEachStatisticalErrorBarGlyph(for: candles, mapper: mapper) { glyph in
            let col = glyph.isUp ? up : down
            for seg in [glyph.spine, glyph.topCap, glyph.bottomCap] {
                context.stroke(linePath(from: seg.start, to: seg.end),
                               with: .color(col.opacity(CandleGlyphAlpha.errorBarSpine)), lineWidth: 1.0)
            }
            let openCircle = Path(ellipseIn: circleRect(center: glyph.openCenter, radius: glyph.openRadius))
            context.fill(openCircle, with: .color(bg))
            context.stroke(openCircle, with: .color(col.opacity(CandleGlyphAlpha.errorBarOpen)), lineWidth: 1.1)
            let d = glyph.diamondRadius, c = glyph.closeCenter
            let diamond = polyPath([
                CGPoint(x: c.x, y: c.y - d), CGPoint(x: c.x + d, y: c.y),
                CGPoint(x: c.x, y: c.y + d), CGPoint(x: c.x - d, y: c.y)
            ])
            if mono && glyph.isUp {
                context.fill(diamond, with: .color(bg))
                context.stroke(diamond, with: .color(col), lineWidth: 1.1)
            } else {
                context.fill(diamond, with: .color(col))
            }
        }
    }

    func drawHorizontalDashesWithSkin(
        in context: inout GraphicsContext, candles: ArraySlice<KLineCandle>, mapper: CoordinateMapper, palette: AppPalette
    ) {
        let up = swiftUIColor(palette.candleUp), down = swiftUIColor(palette.candleDown)
        let openColor = swiftUIColor(palette.candleOpenReference)
        let mono = palette.skinTokens.candles.usesMonochromeDistinction
        CandleGlyphLayout.forEachHorizontalDashGlyph(for: candles, mapper: mapper) { glyph in
            context.stroke(linePath(from: glyph.openDash.start, to: glyph.openDash.end), with: .color(openColor), lineWidth: 1.2)
            let closeDash = linePath(from: glyph.closeDash.start, to: glyph.closeDash.end)
            let style = StrokeStyle(lineWidth: glyph.closeLineWidth, dash: (mono && !glyph.isUp) ? [3, 2] : [])
            context.stroke(closeDash, with: .color(glyph.isUp ? up : down), style: style)
        }
    }

    func drawDirectionalChevronsWithSkin(
        in context: inout GraphicsContext, candles: ArraySlice<KLineCandle>, mapper: CoordinateMapper, palette: AppPalette
    ) {
        let up = swiftUIColor(palette.candleUp), down = swiftUIColor(palette.candleDown)
        let mono = palette.skinTokens.candles.usesMonochromeDistinction
        CandleGlyphLayout.forEachDirectionalChevronGlyph(for: candles, mapper: mapper) { glyph in
            var path = Path()
            path.move(to: glyph.leftPoint)
            path.addLine(to: glyph.tipPoint)
            path.addLine(to: glyph.rightPoint)
            let style = StrokeStyle(lineWidth: glyph.lineWidth, dash: (mono && !glyph.isUp) ? [3, 2] : [])
            context.stroke(path, with: .color(glyph.isUp ? up : down), style: style)
        }
    }

    private func polyPath(_ points: [CGPoint]) -> Path {
        var path = Path()
        guard let first = points.first else { return path }
        path.move(to: first)
        for pt in points.dropFirst() { path.addLine(to: pt) }
        path.closeSubpath()
        return path
    }
}
