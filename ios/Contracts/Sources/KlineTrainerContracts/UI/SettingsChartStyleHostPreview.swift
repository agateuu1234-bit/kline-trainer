// Kline Trainer Swift Contracts — macOS SwiftUI Host 实时联动预览画布（供 Host Canvas 预览使用）

import SwiftUI

struct HostCandleGlyphPreviewCanvas: View {
    let style: CandleGlyphStyle
    let subChartStyle: SubChartBarStyle
    let scheme: AppColorScheme

    var body: some View {
        let palette = AppPalette.forScheme(scheme)
        Canvas { context, size in
            guard size.width > 10, size.height > 10 else { return }
            let preview = SettingsChartStyleContent.linkedPreviewData(candleStyle: style, size: size)
            let mapper = CoordinateMapper(viewport: preview.mainViewport, displayScale: 2.0)
            drawGrid(in: &context, frame: preview.mainFrame, palette: palette)
            drawMainGlyphs(in: &context, candles: preview.candles, mapper: mapper, palette: palette)
            drawSubChart(in: &context, slot: preview.volumeSlot, palette: palette)
            drawSubChart(in: &context, slot: preview.macdSlot, palette: palette)
        }
        .background(swiftUIColor(palette.background))
    }

    private func drawGrid(in context: inout GraphicsContext, frame: CGRect, palette: AppPalette) {
        let gridColor = swiftUIColor(palette.gridLine)
        for step in 1...3 {
            let y = frame.minY + frame.height * CGFloat(step) / 4.0
            let line = linePath(from: CGPoint(x: frame.minX, y: y), to: CGPoint(x: frame.maxX, y: y))
            context.stroke(line, with: .color(gridColor), lineWidth: 0.7)
        }
    }

    private func drawMainGlyphs(
        in context: inout GraphicsContext,
        candles: ArraySlice<KLineCandle>,
        mapper: CoordinateMapper,
        palette: AppPalette
    ) {
        switch style.group {
        case .classic:
            drawClassicGroup(in: &context, candles: candles, mapper: mapper, palette: palette)
        case .minimalGeometric:
            drawMinimalGroup(in: &context, candles: candles, mapper: mapper, palette: palette)
        case .telemetryAndDots:
            drawTelemetryGroup(in: &context, candles: candles, mapper: mapper, palette: palette)
        }
    }

    private func drawClassicGroup(
        in context: inout GraphicsContext,
        candles: ArraySlice<KLineCandle>,
        mapper: CoordinateMapper,
        palette: AppPalette
    ) {
        if style == .ohlcBar {
            drawOHLC(in: &context, candles: candles, mapper: mapper, palette: palette)
        } else {
            drawClassic(in: &context, candles: candles, mapper: mapper, palette: palette)
        }
    }

    private func drawMinimalGroup(
        in context: inout GraphicsContext,
        candles: ArraySlice<KLineCandle>,
        mapper: CoordinateMapper,
        palette: AppPalette
    ) {
        switch style {
        case .tightWaterfallBlocks: drawWaterfall(in: &context, candles: candles, mapper: mapper, palette: palette)
        case .roundedCapsule: drawCapsules(in: &context, candles: candles, mapper: mapper, palette: palette)
        case .dumbbell: drawDumbbells(in: &context, candles: candles, mapper: mapper, palette: palette)
        case .ellipseBubble: drawEllipses(in: &context, candles: candles, mapper: mapper, palette: palette)
        case .soft3DCylinder: drawCylinders(in: &context, candles: candles, mapper: mapper, palette: palette)
        default: drawStepRibbon(in: &context, candles: candles, mapper: mapper, palette: palette)
        }
    }

    private func drawTelemetryGroup(
        in context: inout GraphicsContext,
        candles: ArraySlice<KLineCandle>,
        mapper: CoordinateMapper,
        palette: AppPalette
    ) {
        switch style {
        case .extremeEnvelope: drawExtremeEnvelope(in: &context, candles: candles, mapper: mapper, palette: palette)
        case .openCloseRibbon: drawOpenCloseRibbon(in: &context, candles: candles, mapper: mapper, palette: palette)
        case .closeLineExtremeDots: drawCloseLineExtremeDots(in: &context, candles: candles, mapper: mapper, palette: palette)
        case .ecgPathLine: drawECGPathLine(in: &context, candles: candles, mapper: mapper, palette: palette)
        case .statisticalErrorBar: drawStatisticalErrorBars(in: &context, candles: candles, mapper: mapper, palette: palette)
        case .horizontalDash: drawHorizontalDashes(in: &context, candles: candles, mapper: mapper, palette: palette)
        default: drawDirectionalChevrons(in: &context, candles: candles, mapper: mapper, palette: palette)
        }
    }

}

private extension HostCandleGlyphPreviewCanvas {
    func drawSubChart(in context: inout GraphicsContext, slot: SubChartRenderData, palette: AppPalette) {
        if let zeroY = slot.zeroLineY {
            let zeroPath = linePath(from: CGPoint(x: slot.plotFrame.minX, y: zeroY), to: CGPoint(x: slot.plotFrame.maxX, y: zeroY))
            context.stroke(zeroPath, with: .color(swiftUIColor(palette.subChartZeroLine)), lineWidth: 0.7)
        }
        drawSubChartBars(in: &context, slot: slot, palette: palette)
        drawSubChartLines(in: &context, slot: slot)
    }

    func drawSubChartBars(in context: inout GraphicsContext, slot: SubChartRenderData, palette: AppPalette) {
        switch subChartStyle {
        case .classicBars:
            for item in SubChartBarLayout.classicRects(from: slot.bars) {
                context.fill(Path(item.rect), with: .color(swiftUIColor(item.colorRole.rgba(for: scheme))))
            }
        case .tightGaplessBars:
            drawGaplessCells(
                SubChartBarLayout.tightGaplessRects(bars: slot.bars, plotFrame: slot.plotFrame, zeroLineY: slot.zeroLineY),
                in: &context
            )
        case .gaplessStepArea:
            drawStepAreaSlot(in: &context, slot: slot, palette: palette)
        case .continuousMountain:
            drawMountainSlot(in: &context, slot: slot, palette: palette)
        case .symmetricZeroWave:
            drawSymWaveSlot(in: &context, slot: slot, palette: palette)
        case .compactHeatmapStrip:
            drawGaplessCells(
                SubChartBarLayout.heatmapCells(bars: slot.bars, plotFrame: slot.plotFrame, zeroLineY: slot.zeroLineY),
                in: &context
            )
        case .lollipopPins:
            drawLollipopSlot(in: &context, slot: slot)
        }
    }

    func drawGaplessCells(_ cells: [SubChartGaplessRect], in context: inout GraphicsContext) {
        for item in cells {
            let color = swiftUIColor(item.colorRole.rgba(for: scheme), alphaScale: item.alpha)
            context.fill(Path(item.rect), with: .color(color))
        }
    }

    func drawStepAreaSlot(in context: inout GraphicsContext, slot: SubChartRenderData, palette: AppPalette) {
        let posColor = swiftUIColor(palette.macdBarPositive, alphaScale: SubChartBarAlpha.bipolarSoftFill)
        let negColor = swiftUIColor(palette.macdBarNegative, alphaScale: SubChartBarAlpha.bipolarSoftFill)
        let neutral = swiftUIColor(palette.subChartNeutralSoft)
        for run in SubChartBarLayout.gaplessStepRuns(bars: slot.bars, plotFrame: slot.plotFrame, zeroLineY: slot.zeroLineY) {
            if slot.zeroLineY != nil {
                fillPoly(run.positivePolygonPoints, in: &context, color: posColor)
                fillPoly(run.negativePolygonPoints, in: &context, color: negColor)
            } else {
                fillPoly(run.polygonPoints, in: &context, color: neutral)
            }
        }
    }

    func drawMountainSlot(in context: inout GraphicsContext, slot: SubChartRenderData, palette: AppPalette) {
        let posColor = swiftUIColor(palette.macdBarPositive, alphaScale: SubChartBarAlpha.bipolarSoftFill)
        let negColor = swiftUIColor(palette.macdBarNegative, alphaScale: SubChartBarAlpha.bipolarSoftFill)
        let neutral = swiftUIColor(palette.subChartNeutralSoft)
        for run in SubChartBarLayout.continuousMountainRuns(bars: slot.bars, plotFrame: slot.plotFrame, zeroLineY: slot.zeroLineY) {
            if slot.zeroLineY != nil {
                fillPoly(run.positivePolygonPoints, in: &context, color: posColor)
                fillPoly(run.negativePolygonPoints, in: &context, color: negColor)
            } else {
                fillPoly(run.polygonPoints, in: &context, color: neutral)
            }
        }
    }

    func drawSymWaveSlot(in context: inout GraphicsContext, slot: SubChartRenderData, palette: AppPalette) {
        let posColor = swiftUIColor(palette.macdBarPositive, alphaScale: SubChartBarAlpha.symWaveBipolarFill)
        let negColor = swiftUIColor(palette.macdBarNegative, alphaScale: SubChartBarAlpha.symWaveBipolarFill)
        let neutral = swiftUIColor(palette.subChartNeutralSoft)
        for run in SubChartBarLayout.symmetricZeroWaveRuns(bars: slot.bars, plotFrame: slot.plotFrame, zeroLineY: slot.zeroLineY) {
            if slot.zeroLineY != nil {
                fillPoly(run.bipolarPositivePoints, in: &context, color: posColor)
                fillPoly(run.bipolarNegativePoints, in: &context, color: negColor)
            } else {
                fillPoly(run.unipolarBandPoints, in: &context, color: neutral)
            }
        }
    }

    func drawLollipopSlot(in context: inout GraphicsContext, slot: SubChartRenderData) {
        for pin in SubChartBarLayout.lollipopPins(bars: slot.bars, plotFrame: slot.plotFrame, zeroLineY: slot.zeroLineY) {
            let col = swiftUIColor(pin.colorRole.rgba(for: scheme))
            let stem = linePath(from: pin.stemStart, to: pin.stemEnd)
            context.stroke(stem, with: .color(col.opacity(SubChartBarAlpha.lollipopStem)), lineWidth: 1.0)
            let head = Path(ellipseIn: circleRect(center: pin.headCenter, radius: pin.headRadius))
            context.fill(head, with: .color(col))
        }
    }

    func drawSubChartLines(in context: inout GraphicsContext, slot: SubChartRenderData) {
        for line in slot.polylines {
            let fg = swiftUIColor(line.resolvedColor(for: scheme))
            for seg in line.segments where seg.count >= 2 {
                var path = Path()
                path.move(to: seg[0])
                for pt in seg.dropFirst() { path.addLine(to: pt) }
                context.stroke(path, with: .color(fg), lineWidth: line.lineWidth)
            }
        }
    }

    func fillPoly(_ points: [CGPoint], in context: inout GraphicsContext, color: Color) {
        guard points.count >= 3 else { return }
        var path = Path()
        path.move(to: points[0])
        for pt in points.dropFirst() { path.addLine(to: pt) }
        path.closeSubpath()
        context.fill(path, with: .color(color))
    }

    func linePath(from start: CGPoint, to end: CGPoint) -> Path {
        var path = Path()
        path.move(to: start)
        path.addLine(to: end)
        return path
    }

    func circleRect(center: CGPoint, radius: CGFloat) -> CGRect {
        CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
    }

    func swiftUIColor(_ rgba: AppColorRGBA, alphaScale: Double = 1.0) -> Color {
        Color(.sRGB, red: rgba.red, green: rgba.green, blue: rgba.blue, opacity: rgba.alpha * alphaScale)
    }
}

private extension HostCandleGlyphPreviewCanvas {
    func drawClassic(
        in context: inout GraphicsContext, candles: ArraySlice<KLineCandle>, mapper: CoordinateMapper, palette: AppPalette
    ) {
        let up = swiftUIColor(palette.candleUp), down = swiftUIColor(palette.candleDown)
        CandleGlyphLayout.forEachClassicGlyph(for: candles, mapper: mapper, style: style) { glyph in
            let color = glyph.isUp ? up : down
            for seg in [glyph.fullWick, glyph.upperWick, glyph.lowerWick].compactMap({ $0 }) {
                context.stroke(linePath(from: seg.start, to: seg.end), with: .color(color), lineWidth: 1.0)
            }
            if glyph.isHollow {
                context.stroke(Path(glyph.bodyRect.insetBy(dx: 0.5, dy: 0.5)), with: .color(color), lineWidth: 1.0)
            } else {
                context.fill(Path(glyph.bodyRect), with: .color(color))
            }
        }
    }

    func drawOHLC(
        in context: inout GraphicsContext, candles: ArraySlice<KLineCandle>, mapper: CoordinateMapper, palette: AppPalette
    ) {
        let up = swiftUIColor(palette.candleUp), down = swiftUIColor(palette.candleDown)
        CandleGlyphLayout.forEachOHLCBarGlyph(for: candles, mapper: mapper) { glyph in
            var path = Path()
            for seg in [glyph.spine, glyph.openTick, glyph.closeTick] {
                path.move(to: seg.start)
                path.addLine(to: seg.end)
            }
            context.stroke(path, with: .color(glyph.isUp ? up : down), lineWidth: glyph.lineWidth)
        }
    }

    func drawWaterfall(
        in context: inout GraphicsContext, candles: ArraySlice<KLineCandle>, mapper: CoordinateMapper, palette: AppPalette
    ) {
        let up = swiftUIColor(palette.candleUp), down = swiftUIColor(palette.candleDown)
        CandleGlyphLayout.forEachWaterfallBlockGlyph(for: candles, mapper: mapper) { glyph in
            context.fill(Path(glyph.rect), with: .color(glyph.isUp ? up : down))
        }
    }

    func drawCapsules(
        in context: inout GraphicsContext, candles: ArraySlice<KLineCandle>, mapper: CoordinateMapper, palette: AppPalette
    ) {
        let up = swiftUIColor(palette.candleUp), down = swiftUIColor(palette.candleDown)
        let upOuter = swiftUIColor(palette.candleUp, alphaScale: CandleGlyphAlpha.capsuleOuter)
        let downOuter = swiftUIColor(palette.candleDown, alphaScale: CandleGlyphAlpha.capsuleOuter)
        CandleGlyphLayout.forEachCapsuleGlyph(for: candles, mapper: mapper) { glyph in
            let outer = Path(roundedRect: glyph.outerRect, cornerRadius: glyph.cornerRadius)
            let inner = Path(roundedRect: glyph.innerRect, cornerRadius: glyph.cornerRadius)
            context.fill(outer, with: .color(glyph.isUp ? upOuter : downOuter))
            context.fill(inner, with: .color(glyph.isUp ? up : down))
        }
    }

    func drawDumbbells(
        in context: inout GraphicsContext, candles: ArraySlice<KLineCandle>, mapper: CoordinateMapper, palette: AppPalette
    ) {
        let up = swiftUIColor(palette.candleUp), down = swiftUIColor(palette.candleDown)
        CandleGlyphLayout.forEachDumbbellGlyph(for: candles, mapper: mapper) { glyph in
            let col = glyph.isUp ? up : down
            let spine = linePath(from: glyph.spine.start, to: glyph.spine.end)
            context.stroke(spine, with: .color(col.opacity(CandleGlyphAlpha.dumbbellSpine)), lineWidth: 1.0)
            let stem = linePath(from: glyph.stem.start, to: glyph.stem.end)
            context.stroke(stem, with: .color(col), lineWidth: glyph.stemLineWidth)
            context.fill(Path(ellipseIn: circleRect(center: glyph.closeCenter, radius: glyph.closeRadius)), with: .color(col))
            context.fill(Path(ellipseIn: circleRect(center: glyph.openCenter, radius: glyph.openRadius)), with: .color(col))
        }
    }

    func drawEllipses(
        in context: inout GraphicsContext, candles: ArraySlice<KLineCandle>, mapper: CoordinateMapper, palette: AppPalette
    ) {
        let up = swiftUIColor(palette.candleUp, alphaScale: CandleGlyphAlpha.ellipseFill)
        let down = swiftUIColor(palette.candleDown, alphaScale: CandleGlyphAlpha.ellipseFill)
        CandleGlyphLayout.forEachEllipseBubbleGlyph(for: candles, mapper: mapper) { glyph in
            context.fill(Path(ellipseIn: glyph.rect), with: .color(glyph.isUp ? up : down))
        }
    }

    func drawCylinders(
        in context: inout GraphicsContext, candles: ArraySlice<KLineCandle>, mapper: CoordinateMapper, palette: AppPalette
    ) {
        let up = swiftUIColor(palette.candleUp), down = swiftUIColor(palette.candleDown)
        CandleGlyphLayout.forEachCylinderGlyph(for: candles, mapper: mapper) { glyph in
            context.fill(Path(roundedRect: glyph.rect, cornerRadius: glyph.cornerRadius), with: .color(glyph.isUp ? up : down))
        }
    }

    func drawStepRibbon(
        in context: inout GraphicsContext, candles: ArraySlice<KLineCandle>, mapper: CoordinateMapper, palette: AppPalette
    ) {
        let upBlock = swiftUIColor(palette.candleUp, alphaScale: CandleGlyphAlpha.stepUpBlock)
        let downBlock = swiftUIColor(palette.candleDown, alphaScale: CandleGlyphAlpha.stepDownBlock)
        var stepPath = Path()
        CandleGlyphLayout.forEachStepRibbonItem(for: candles, mapper: mapper) { item in
            context.fill(Path(item.block.rect), with: .color(item.block.isUp ? upBlock : downBlock))
            if item.startsNewRun { stepPath.move(to: item.stepStart) } else { stepPath.addLine(to: item.stepStart) }
            stepPath.addLine(to: item.stepEnd)
        }
        context.stroke(stepPath, with: .color(swiftUIColor(palette.candleStepLine)), lineWidth: 1.9)
    }

    func drawExtremeEnvelope(
        in context: inout GraphicsContext, candles: ArraySlice<KLineCandle>, mapper: CoordinateMapper, palette: AppPalette
    ) {
        let up = swiftUIColor(palette.candleUp), down = swiftUIColor(palette.candleDown)
        let stroke = swiftUIColor(palette.candleEnvelopeStroke)
        for run in CandleGlyphLayout.extremeEnvelopeRuns(for: candles, mapper: mapper) {
            if let single = run.samples.first, run.samples.count == 1 {
                let top = CGPoint(x: single.centerX, y: single.yHigh)
                let bot = CGPoint(x: single.centerX, y: single.yLow)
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
                context.stroke(line, with: .color(cur.isUpFromPrevious ? up : down), lineWidth: 1.9)
            }
        }
    }

    func drawOpenCloseRibbon(
        in context: inout GraphicsContext, candles: ArraySlice<KLineCandle>, mapper: CoordinateMapper, palette: AppPalette
    ) {
        let up = swiftUIColor(palette.candleUp), down = swiftUIColor(palette.candleDown)
        let openColor = swiftUIColor(palette.candleOpenReference), dotColor = swiftUIColor(palette.candleSubtleDot)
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
                context.stroke(closeLine, with: .color(fg), lineWidth: 1.8)
            }
        }
    }

    func drawCloseLineExtremeDots(
        in context: inout GraphicsContext, candles: ArraySlice<KLineCandle>, mapper: CoordinateMapper, palette: AppPalette
    ) {
        let up = swiftUIColor(palette.candleUp), down = swiftUIColor(palette.candleDown)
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
                context.stroke(line, with: .color(cur.isUpFromPrevious ? up : down), lineWidth: 1.85)
            }
        }
    }

    func drawECGPathLine(
        in context: inout GraphicsContext, candles: ArraySlice<KLineCandle>, mapper: CoordinateMapper, palette: AppPalette
    ) {
        let up = swiftUIColor(palette.candleUp), down = swiftUIColor(palette.candleDown)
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
            context.stroke(path, with: .color(bar.isUp ? up : down), lineWidth: 1.35)
        }
    }

    func drawStatisticalErrorBars(
        in context: inout GraphicsContext, candles: ArraySlice<KLineCandle>, mapper: CoordinateMapper, palette: AppPalette
    ) {
        let up = swiftUIColor(palette.candleUp), down = swiftUIColor(palette.candleDown)
        let bg = swiftUIColor(palette.background)
        CandleGlyphLayout.forEachStatisticalErrorBarGlyph(for: candles, mapper: mapper) { glyph in
            let col = glyph.isUp ? up : down
            for seg in [glyph.spine, glyph.topCap, glyph.bottomCap] {
                let path = linePath(from: seg.start, to: seg.end)
                context.stroke(path, with: .color(col.opacity(CandleGlyphAlpha.errorBarSpine)), lineWidth: 1.0)
            }
            let openCircle = Path(ellipseIn: circleRect(center: glyph.openCenter, radius: glyph.openRadius))
            context.fill(openCircle, with: .color(bg))
            context.stroke(openCircle, with: .color(col.opacity(CandleGlyphAlpha.errorBarOpen)), lineWidth: 1.1)
            let d = glyph.diamondRadius, c = glyph.closeCenter
            fillPoly(
                [CGPoint(x: c.x, y: c.y - d), CGPoint(x: c.x + d, y: c.y), CGPoint(x: c.x, y: c.y + d), CGPoint(x: c.x - d, y: c.y)],
                in: &context, color: col
            )
        }
    }

    func drawHorizontalDashes(
        in context: inout GraphicsContext, candles: ArraySlice<KLineCandle>, mapper: CoordinateMapper, palette: AppPalette
    ) {
        let up = swiftUIColor(palette.candleUp), down = swiftUIColor(palette.candleDown)
        let openColor = swiftUIColor(palette.candleOpenReference)
        CandleGlyphLayout.forEachHorizontalDashGlyph(for: candles, mapper: mapper) { glyph in
            context.stroke(linePath(from: glyph.openDash.start, to: glyph.openDash.end), with: .color(openColor), lineWidth: 1.2)
            let closeDash = linePath(from: glyph.closeDash.start, to: glyph.closeDash.end)
            context.stroke(closeDash, with: .color(glyph.isUp ? up : down), lineWidth: glyph.closeLineWidth)
        }
    }

    func drawDirectionalChevrons(
        in context: inout GraphicsContext, candles: ArraySlice<KLineCandle>, mapper: CoordinateMapper, palette: AppPalette
    ) {
        let up = swiftUIColor(palette.candleUp), down = swiftUIColor(palette.candleDown)
        CandleGlyphLayout.forEachDirectionalChevronGlyph(for: candles, mapper: mapper) { glyph in
            var path = Path()
            path.move(to: glyph.leftPoint)
            path.addLine(to: glyph.tipPoint)
            path.addLine(to: glyph.rightPoint)
            context.stroke(path, with: .color(glyph.isUp ? up : down), lineWidth: glyph.lineWidth)
        }
    }

}
