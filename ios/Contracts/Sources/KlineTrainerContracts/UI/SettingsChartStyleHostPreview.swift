// Kline Trainer Swift Contracts — macOS SwiftUI Host 实时联动预览画布（供 Host Canvas 预览使用）

import SwiftUI

struct HostCandleGlyphPreviewCanvas: View {
    let style: CandleGlyphStyle
    let subChartStyle: SubChartBarStyle
    let scheme: AppColorScheme
    var chartSkin: AppChartSkin = .default

    var effectiveScheme: AppColorScheme {
        chartSkin.effectiveColorScheme(for: scheme)
    }

    var body: some View {
        let eff = effectiveScheme
        let palette = AppPalette.palette(for: eff, skin: chartSkin)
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
            drawOHLCWithSkin(in: &context, candles: candles, mapper: mapper, palette: palette)
        } else {
            drawClassicWithSkin(in: &context, candles: candles, mapper: mapper, palette: palette)
        }
    }

    private func drawMinimalGroup(
        in context: inout GraphicsContext,
        candles: ArraySlice<KLineCandle>,
        mapper: CoordinateMapper,
        palette: AppPalette
    ) {
        switch style {
        case .tightWaterfallBlocks: drawWaterfallWithSkin(in: &context, candles: candles, mapper: mapper, palette: palette)
        case .roundedCapsule: drawCapsulesWithSkin(in: &context, candles: candles, mapper: mapper, palette: palette)
        case .dumbbell: drawDumbbellsWithSkin(in: &context, candles: candles, mapper: mapper, palette: palette)
        case .ellipseBubble: drawEllipsesWithSkin(in: &context, candles: candles, mapper: mapper, palette: palette)
        case .soft3DCylinder: drawCylindersWithSkin(in: &context, candles: candles, mapper: mapper, palette: palette)
        default: drawStepRibbonWithSkin(in: &context, candles: candles, mapper: mapper, palette: palette)
        }
    }

    private func drawTelemetryGroup(
        in context: inout GraphicsContext,
        candles: ArraySlice<KLineCandle>,
        mapper: CoordinateMapper,
        palette: AppPalette
    ) {
        switch style {
        case .extremeEnvelope: drawExtremeEnvelopeWithSkin(in: &context, candles: candles, mapper: mapper, palette: palette)
        case .openCloseRibbon: drawOpenCloseRibbonWithSkin(in: &context, candles: candles, mapper: mapper, palette: palette)
        case .closeLineExtremeDots: drawCloseLineExtremeDotsWithSkin(in: &context, candles: candles, mapper: mapper, palette: palette)
        case .ecgPathLine: drawECGPathLineWithSkin(in: &context, candles: candles, mapper: mapper, palette: palette)
        case .statisticalErrorBar: drawStatisticalErrorBarsWithSkin(in: &context, candles: candles, mapper: mapper, palette: palette)
        case .horizontalDash: drawHorizontalDashesWithSkin(in: &context, candles: candles, mapper: mapper, palette: palette)
        default: drawDirectionalChevronsWithSkin(in: &context, candles: candles, mapper: mapper, palette: palette)
        }
    }

}

extension HostCandleGlyphPreviewCanvas {
    func drawSubChart(in context: inout GraphicsContext, slot: SubChartRenderData, palette: AppPalette) {
        if let zeroY = slot.zeroLineY {
            let zeroPath = linePath(from: CGPoint(x: slot.plotFrame.minX, y: zeroY), to: CGPoint(x: slot.plotFrame.maxX, y: zeroY))
            context.stroke(zeroPath, with: .color(swiftUIColor(palette.subChartZeroLine)), lineWidth: 0.7)
        }
        drawSubChartBars(in: &context, slot: slot, palette: palette)
        drawSubChartLines(in: &context, slot: slot)
    }

    func drawSubChartBars(in context: inout GraphicsContext, slot: SubChartRenderData, palette: AppPalette) {
        let eff = effectiveScheme
        let mono = palette.skinTokens.candles.usesMonochromeDistinction
        let paperFill = swiftUIColor(palette.background)
        switch subChartStyle {
        case .classicBars:
            for item in SubChartBarLayout.classicRects(from: slot.bars) {
                let col = swiftUIColor(item.colorRole.rgba(for: eff, skin: chartSkin))
                if mono && (item.colorRole == .candleUp || item.colorRole == .macdBarPositive) {
                    context.fill(Path(item.rect), with: .color(paperFill))
                    context.stroke(Path(item.rect.insetBy(dx: 0.5, dy: 0.5)), with: .color(col), lineWidth: 1.0)
                } else {
                    context.fill(Path(item.rect), with: .color(col))
                }
            }
        case .tightGaplessBars:
            drawGaplessCells(
                SubChartBarLayout.tightGaplessRects(bars: slot.bars, plotFrame: slot.plotFrame, zeroLineY: slot.zeroLineY),
                in: &context,
                palette: palette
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
                in: &context,
                palette: palette
            )
        case .lollipopPins:
            drawLollipopSlot(in: &context, slot: slot, palette: palette)
        }
    }

    func drawGaplessCells(_ cells: [SubChartGaplessRect], in context: inout GraphicsContext, palette: AppPalette) {
        let eff = effectiveScheme
        let mono = palette.skinTokens.candles.usesMonochromeDistinction
        let paperFill = swiftUIColor(palette.background)
        for item in cells {
            let color = swiftUIColor(item.colorRole.rgba(for: eff, skin: chartSkin), alphaScale: item.alpha)
            if mono && (item.colorRole == .candleUp || item.colorRole == .macdBarPositive) {
                context.fill(Path(item.rect), with: .color(paperFill))
                context.stroke(Path(item.rect.insetBy(dx: 0.5, dy: 0.5)), with: .color(color), lineWidth: 0.9)
            } else {
                context.fill(Path(item.rect), with: .color(color))
            }
        }
    }

    func drawStepAreaSlot(in context: inout GraphicsContext, slot: SubChartRenderData, palette: AppPalette) {
        let posColor = swiftUIColor(palette.macdBarPositive, alphaScale: SubChartBarAlpha.bipolarSoftFill)
        let negColor = swiftUIColor(palette.macdBarNegative, alphaScale: SubChartBarAlpha.bipolarSoftFill)
        let neutral = swiftUIColor(palette.subChartNeutralSoft)
        let mono = palette.skinTokens.candles.usesMonochromeDistinction
        let posStroke = swiftUIColor(palette.macdBarPositive)
        let negStroke = swiftUIColor(palette.macdBarNegative)
        for run in SubChartBarLayout.gaplessStepRuns(bars: slot.bars, plotFrame: slot.plotFrame, zeroLineY: slot.zeroLineY) {
            if slot.zeroLineY != nil {
                fillPoly(run.positivePolygonPoints, in: &context, color: posColor)
                fillPoly(run.negativePolygonPoints, in: &context, color: negColor)
                if mono {
                    strokePoly(run.positivePolygonPoints, in: &context, color: posStroke, dashed: false)
                    strokePoly(run.negativePolygonPoints, in: &context, color: negStroke, dashed: true)
                }
            } else {
                fillPoly(run.polygonPoints, in: &context, color: neutral)
            }
        }
    }

    func drawMountainSlot(in context: inout GraphicsContext, slot: SubChartRenderData, palette: AppPalette) {
        let posColor = swiftUIColor(palette.macdBarPositive, alphaScale: SubChartBarAlpha.bipolarSoftFill)
        let negColor = swiftUIColor(palette.macdBarNegative, alphaScale: SubChartBarAlpha.bipolarSoftFill)
        let neutral = swiftUIColor(palette.subChartNeutralSoft)
        let mono = palette.skinTokens.candles.usesMonochromeDistinction
        let posStroke = swiftUIColor(palette.macdBarPositive)
        let negStroke = swiftUIColor(palette.macdBarNegative)
        for run in SubChartBarLayout.continuousMountainRuns(bars: slot.bars, plotFrame: slot.plotFrame, zeroLineY: slot.zeroLineY) {
            if slot.zeroLineY != nil {
                fillPoly(run.positivePolygonPoints, in: &context, color: posColor)
                fillPoly(run.negativePolygonPoints, in: &context, color: negColor)
                if mono {
                    strokePoly(run.positivePolygonPoints, in: &context, color: posStroke, dashed: false)
                    strokePoly(run.negativePolygonPoints, in: &context, color: negStroke, dashed: true)
                }
            } else {
                fillPoly(run.polygonPoints, in: &context, color: neutral)
            }
        }
    }

    func drawSymWaveSlot(in context: inout GraphicsContext, slot: SubChartRenderData, palette: AppPalette) {
        let posColor = swiftUIColor(palette.macdBarPositive, alphaScale: SubChartBarAlpha.symWaveBipolarFill)
        let negColor = swiftUIColor(palette.macdBarNegative, alphaScale: SubChartBarAlpha.symWaveBipolarFill)
        let neutral = swiftUIColor(palette.subChartNeutralSoft)
        let mono = palette.skinTokens.candles.usesMonochromeDistinction
        let posStroke = swiftUIColor(palette.macdBarPositive)
        let negStroke = swiftUIColor(palette.macdBarNegative)
        for run in SubChartBarLayout.symmetricZeroWaveRuns(bars: slot.bars, plotFrame: slot.plotFrame, zeroLineY: slot.zeroLineY) {
            if slot.zeroLineY != nil {
                fillPoly(run.bipolarPositivePoints, in: &context, color: posColor)
                fillPoly(run.bipolarNegativePoints, in: &context, color: negColor)
                if mono {
                    strokePoly(run.bipolarPositivePoints, in: &context, color: posStroke, dashed: false)
                    strokePoly(run.bipolarNegativePoints, in: &context, color: negStroke, dashed: true)
                }
            } else {
                fillPoly(run.unipolarBandPoints, in: &context, color: neutral)
            }
        }
    }

    func drawLollipopSlot(in context: inout GraphicsContext, slot: SubChartRenderData, palette: AppPalette) {
        let eff = effectiveScheme
        let mono = palette.skinTokens.candles.usesMonochromeDistinction
        let paperFill = swiftUIColor(palette.background)
        for pin in SubChartBarLayout.lollipopPins(bars: slot.bars, plotFrame: slot.plotFrame, zeroLineY: slot.zeroLineY) {
            let col = swiftUIColor(pin.colorRole.rgba(for: eff, skin: chartSkin))
            let stem = linePath(from: pin.stemStart, to: pin.stemEnd)
            context.stroke(stem, with: .color(col.opacity(SubChartBarAlpha.lollipopStem)), lineWidth: 1.0)
            let head = Path(ellipseIn: circleRect(center: pin.headCenter, radius: pin.headRadius))
            if mono && (pin.colorRole == .candleUp || pin.colorRole == .macdBarPositive) {
                context.fill(head, with: .color(paperFill))
                context.stroke(head, with: .color(col), lineWidth: 1.0)
            } else {
                context.fill(head, with: .color(col))
            }
        }
    }

    func drawSubChartLines(in context: inout GraphicsContext, slot: SubChartRenderData) {
        let eff = effectiveScheme
        for line in slot.polylines {
            let fg = swiftUIColor(line.resolvedColor(for: eff, skin: chartSkin))
            for seg in line.segments where seg.count >= 2 {
                var path = Path()
                path.move(to: seg[0])
                for pt in seg.dropFirst() { path.addLine(to: pt) }
                context.stroke(path, with: .color(fg), lineWidth: line.lineWidth)
            }
        }
    }

    func strokePoly(_ points: [CGPoint], in context: inout GraphicsContext, color: Color, dashed: Bool) {
        guard points.count >= 3 else { return }
        var path = Path()
        path.move(to: points[0])
        for pt in points.dropFirst() { path.addLine(to: pt) }
        path.closeSubpath()
        context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 1.0, dash: dashed ? [3, 2] : []))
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

