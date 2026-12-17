#if canImport(UIKit)
import CoreGraphics
import UIKit

extension KLineView {

    func drawIntradayChart(
        ctx: CGContext,
        state: IntradayRenderState,
        scale: CGFloat,
        scheme: AppColorScheme
    ) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        UIGraphicsPushContext(ctx)
        defer { UIGraphicsPopContext() }

        let palette = currentPalette
        let sanitizer = DisplayTextSanitizer(skin: renderState.chartSkin, mode: copySanitizationMode)

        drawIntradayGridAndBaseline(ctx: ctx, state: state, palette: palette, scale: scale)
        drawIntradaySyncedHighlightBand(ctx: ctx, state: state, palette: palette)
        drawIntradayPriceAreaAndCurves(ctx: ctx, state: state, palette: palette)
        drawIntradayVolumeBars(ctx: ctx, state: state, palette: palette)
        drawIntradayMarkers(ctx: ctx, state: state, palette: palette)
        drawIntradayAxisLabels(ctx: ctx, state: state, palette: palette)

        if showsFusedTopBar, let legend = renderState.indicatorLegend, legend.topBarRect.height > 0 {
            drawFusedTopBar(ctx: ctx, legend: legend, scheme: scheme)
        }
        drawIntradayReadoutStrip(ctx: ctx, state: state, palette: palette, sanitizer: sanitizer)
        drawIntradayCrosshairOrSynced(ctx: ctx, state: state, palette: palette, sanitizer: sanitizer)
    }

    private func drawIntradayGridAndBaseline(
        ctx: CGContext,
        state: IntradayRenderState,
        palette: UIChartPalette,
        scale: CGFloat
    ) {
        let hairline = 1.0 / max(1.0, scale)
        ctx.saveGState()
        defer { ctx.restoreGState() }

        palette.gridLine.setStroke()
        ctx.setLineWidth(hairline)
        for tick in state.priceAxisTicks where tick.direction != 0 {
            ctx.move(to: CGPoint(x: state.mainPlotFrame.minX, y: tick.y))
            ctx.addLine(to: CGPoint(x: state.mainPlotFrame.maxX, y: tick.y))
        }
        // Volume plot top border
        ctx.move(to: CGPoint(x: state.volumePlotFrame.minX, y: state.volumePlotFrame.minY))
        ctx.addLine(to: CGPoint(x: state.volumePlotFrame.maxX, y: state.volumePlotFrame.minY))
        ctx.strokePath()

        // 0% previousClose reference baseline
        palette.intradayReferenceBaseline.setStroke()
        ctx.setLineWidth(hairline)
        ctx.setLineDash(phase: 0, lengths: [4, 3])
        ctx.move(to: CGPoint(x: state.mainPlotFrame.minX, y: state.baselineY))
        ctx.addLine(to: CGPoint(x: state.mainPlotFrame.maxX, y: state.baselineY))
        ctx.strokePath()

        // Day dividers (5-day) or midday divider (1-day)
        palette.intradayDayDivider.setStroke()
        ctx.setLineDash(phase: 0, lengths: [2, 3])
        if state.mode == .oneDay {
            let midX = state.mainPlotFrame.midX
            ctx.move(to: CGPoint(x: midX, y: state.mainPlotFrame.minY))
            ctx.addLine(to: CGPoint(x: midX, y: state.volumePlotFrame.maxY))
        } else {
            for day in state.days {
                guard let divX = day.dividerX else { continue }
                ctx.move(to: CGPoint(x: divX, y: state.mainPlotFrame.minY))
                ctx.addLine(to: CGPoint(x: divX, y: state.volumePlotFrame.maxY))
            }
        }
        ctx.strokePath()
        ctx.setLineDash(phase: 0, lengths: [])
    }

    private func drawIntradaySyncedHighlightBand(
        ctx: CGContext,
        state: IntradayRenderState,
        palette: UIChartPalette
    ) {
        guard state.crosshair == nil, let band = state.syncedHighlightBandRect else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        palette.syncedCrosshairHighlightBandFill.setFill()
        ctx.fill(band)
        palette.syncedCrosshairHighlightBandBorder.setStroke()
        ctx.setLineWidth(0.5)
        ctx.move(to: CGPoint(x: band.minX, y: band.minY))
        ctx.addLine(to: CGPoint(x: band.minX, y: band.maxY))
        ctx.move(to: CGPoint(x: band.maxX, y: band.minY))
        ctx.addLine(to: CGPoint(x: band.maxX, y: band.maxY))
        ctx.strokePath()
    }

    private func drawIntradayPriceAreaAndCurves(
        ctx: CGContext,
        state: IntradayRenderState,
        palette: UIChartPalette
    ) {
        guard !state.points.isEmpty else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.clip(to: state.mainPlotFrame)

        if state.points.count >= 2 {
            let areaPath = CGMutablePath()
            let first = state.points[0]
            areaPath.move(to: CGPoint(x: first.x, y: state.mainPlotFrame.maxY))
            areaPath.addLine(to: CGPoint(x: first.x, y: first.priceY))
            for pt in state.points.dropFirst() {
                areaPath.addLine(to: CGPoint(x: pt.x, y: pt.priceY))
            }
            let last = state.points[state.points.count - 1]
            areaPath.addLine(to: CGPoint(x: last.x, y: state.mainPlotFrame.maxY))
            areaPath.closeSubpath()

            let space = CGColorSpaceCreateDeviceRGB()
            let colors = [palette.intradayPriceAreaTop.cgColor, palette.intradayPriceAreaBottom.cgColor] as CFArray
            if let gradient = CGGradient(colorsSpace: space, colors: colors, locations: [0, 1]) {
                ctx.saveGState()
                ctx.addPath(areaPath)
                ctx.clip()
                ctx.drawLinearGradient(
                    gradient,
                    start: CGPoint(x: state.mainPlotFrame.midX, y: state.mainPlotFrame.minY),
                    end: CGPoint(x: state.mainPlotFrame.midX, y: state.mainPlotFrame.maxY),
                    options: []
                )
                ctx.restoreGState()
            }
        }

        // Price polyline
        palette.intradayPriceLine.setStroke()
        ctx.setLineWidth(1.25)
        ctx.setLineJoin(.round)
        ctx.setLineCap(.round)
        if state.points.count == 1 {
            let p = state.points[0]
            palette.intradayPriceLine.setFill()
            ctx.fillEllipse(in: CGRect(x: p.x - 1.5, y: p.priceY - 1.5, width: 3, height: 3))
        } else {
            ctx.move(to: CGPoint(x: state.points[0].x, y: state.points[0].priceY))
            for pt in state.points.dropFirst() {
                ctx.addLine(to: CGPoint(x: pt.x, y: pt.priceY))
            }
            ctx.strokePath()
        }

        // VWAP polyline
        palette.intradayAverageLine.setStroke()
        ctx.setLineWidth(1.1)
        if palette.intradayAverageLineDashed {
            ctx.setLineDash(phase: 0, lengths: [4, 3])
        }
        if state.points.count >= 2 {
            ctx.move(to: CGPoint(x: state.points[0].x, y: state.points[0].vwapY))
            for pt in state.points.dropFirst() {
                ctx.addLine(to: CGPoint(x: pt.x, y: pt.vwapY))
            }
            ctx.strokePath()
        }
        ctx.setLineDash(phase: 0, lengths: [])
    }

    private func drawIntradayVolumeBars(
        ctx: CGContext,
        state: IntradayRenderState,
        palette: UIChartPalette
    ) {
        guard !state.volumeBars.isEmpty else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        for bar in state.volumeBars where bar.bottomY > bar.topY {
            let color: UIColor
            if bar.direction > 0 { color = palette.intradayVolumeUp }
            else if bar.direction < 0 { color = palette.intradayVolumeDown }
            else { color = palette.intradayVolumeFlat }
            color.setFill()
            ctx.fill(CGRect(x: bar.x, y: bar.topY, width: bar.width, height: bar.bottomY - bar.topY))
        }
    }

    private func drawIntradayMarkers(
        ctx: CGContext,
        state: IntradayRenderState,
        palette: UIChartPalette
    ) {
        guard !state.markers.isEmpty else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        let radius: CGFloat = 5
        let font = UIFont.boldSystemFont(ofSize: 10)
        for marker in state.markers {
            let fill: UIColor
            let textCol: UIColor
            let stroke: UIColor?
            let letter: String
            switch marker.direction {
            case .buy:
                fill = palette.buyMarkerFill
                textCol = palette.buyMarkerText
                stroke = palette.buyMarkerStroke
                letter = "B"
            case .sell:
                fill = palette.sellMarkerFill
                textCol = palette.sellMarkerText
                stroke = palette.sellMarkerStroke
                letter = "S"
            }
            fill.setFill()
            let dotRect = CGRect(x: marker.x - radius, y: marker.y - radius, width: radius * 2, height: radius * 2)
            ctx.fillEllipse(in: dotRect)
            if let stroke {
                ctx.setStrokeColor(stroke.cgColor)
                ctx.setLineWidth(1.0)
                ctx.strokeEllipse(in: dotRect.insetBy(dx: 0.5, dy: 0.5))
            }
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: textCol]
            let str = letter as NSString
            let size = str.size(withAttributes: attrs)
            str.draw(at: CGPoint(x: marker.x - size.width * 0.5, y: marker.y - size.height * 0.5), withAttributes: attrs)
        }
    }

    private func drawIntradayAxisLabels(
        ctx: CGContext,
        state: IntradayRenderState,
        palette: UIChartPalette
    ) {
        let axisFont = UIFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .regular)
        for tick in state.priceAxisTicks {
            let color: UIColor = tick.direction > 0
                ? palette.candleUp
                : (tick.direction < 0 ? palette.candleDown : palette.text.withAlphaComponent(0.85))
            let yClamped = min(max(tick.y - 6, state.mainPlotFrame.minY + 1), state.mainPlotFrame.maxY - 13)
            drawAxisText(tick.priceText, at: CGPoint(x: state.mainPlotFrame.minX + 3, y: yClamped), font: axisFont, color: color, align: .left, maxWidth: 64)
            drawAxisText(tick.percentText, at: CGPoint(x: state.mainPlotFrame.maxX - 67, y: yClamped), font: axisFont, color: color, align: .right, maxWidth: 64)
        }

        let maxVolText = AxisGridLayout.formatVolume(state.maxVolume)
        drawAxisText(maxVolText, at: CGPoint(x: state.volumePlotFrame.minX + 3, y: state.volumePlotFrame.minY + 1), font: axisFont, color: palette.text.withAlphaComponent(0.70), align: .left, maxWidth: 60)

        let timeFont = UIFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .regular)
        let timeColor = palette.text.withAlphaComponent(0.75)
        for tick in state.timeAxisTicks {
            let boxW: CGFloat = 68
            let xPos: CGFloat
            let align: NSTextAlignment
            if tick.alignment < 0 {
                xPos = state.timeAxisRect.minX + 2
                align = .left
            } else if tick.alignment > 0 {
                xPos = state.timeAxisRect.maxX - boxW - 2
                align = .right
            } else {
                xPos = min(max(tick.x - boxW * 0.5, state.timeAxisRect.minX), state.timeAxisRect.maxX - boxW)
                align = .center
            }
            drawAxisText(tick.text, at: CGPoint(x: xPos, y: state.timeAxisRect.minY + 2), font: timeFont, color: timeColor, align: align, maxWidth: boxW)
        }
    }

    private func drawIntradayReadoutStrip(
        ctx: CGContext,
        state: IntradayRenderState,
        palette: UIChartPalette,
        sanitizer: DisplayTextSanitizer
    ) {
        guard state.readoutRect.height > 0 else { return }
        let focusPoint = state.crosshair?.point
            ?? state.syncedPointIndex.flatMap { state.points.indices.contains($0) ? state.points[$0] : nil }
            ?? state.points.last
        guard let pt = focusPoint else { return }

        let pct = state.previousClose > 0 ? ((pt.close - state.previousClose) / state.previousClose) * 100.0 : 0.0
        let pctText = abs(pct) < 1e-9 ? "0.00%" : String(format: "%+.2f%%", pct)
        let dirColor: UIColor = pt.close > state.previousClose
            ? palette.candleUp
            : (pt.close < state.previousClose ? palette.candleDown : palette.text)

        let font = UIFont.monospacedDigitSystemFont(
            ofSize: isCompactMultiGridLegend ? 8.5 : 10,
            weight: .medium
        )
        let modeBadge = showsFusedTopBar ? "" : "\(sanitizer.intradayShortLabel(for: state.mode)) "
        let segments: [(String, UIColor)] = [
            ("\(modeBadge)\(sanitizer.intradayPriceLabel) ", palette.text.withAlphaComponent(0.75)),
            (String(format: "%.2f", pt.close), dirColor),
            ("  \(pctText)", dirColor),
            ("  \(sanitizer.intradayVwapLabel) \(String(format: "%.2f", pt.vwap))", palette.intradayAverageLine),
            ("  \(sanitizer.crosshairVolumeLabel) \(AxisGridLayout.formatVolume(pt.volume))", palette.text.withAlphaComponent(0.75)),
        ]
        var cursorX = state.readoutRect.minX + 6
        let maxX = state.readoutRect.maxX - 4
        let y = state.readoutRect.minY + max(0, (state.readoutRect.height - 12) * 0.5)
        for (text, color) in segments {
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
            let size = (text as NSString).size(withAttributes: attrs)
            if cursorX + size.width > maxX { break }
            (text as NSString).draw(at: CGPoint(x: cursorX, y: y), withAttributes: attrs)
            cursorX += size.width
        }
    }

    private func drawIntradayCrosshairOrSynced(
        ctx: CGContext,
        state: IntradayRenderState,
        palette: UIChartPalette,
        sanitizer: DisplayTextSanitizer
    ) {
        if let crosshair = state.crosshair {
            drawIntradayPrimaryCrosshair(ctx: ctx, state: state, crosshair: crosshair, palette: palette, sanitizer: sanitizer)
        } else if let syncedX = state.syncedCrosshairX {
            drawIntradaySyncedCrosshair(ctx: ctx, state: state, syncedX: syncedX, palette: palette)
        }
    }

    private func drawIntradayPrimaryCrosshair(
        ctx: CGContext,
        state: IntradayRenderState,
        crosshair: IntradayCrosshairResolved,
        palette: UIChartPalette,
        sanitizer: DisplayTextSanitizer
    ) {
        ctx.saveGState()
        palette.text.withAlphaComponent(CrosshairLayout.lineAlpha).setStroke()
        ctx.setLineWidth(CrosshairLayout.lineWidthPt)
        ctx.move(to: CGPoint(x: state.mainPlotFrame.minX, y: crosshair.horizontalY))
        ctx.addLine(to: CGPoint(x: state.mainPlotFrame.maxX, y: crosshair.horizontalY))
        ctx.move(to: CGPoint(x: crosshair.verticalX, y: state.mainPlotFrame.minY))
        ctx.addLine(to: CGPoint(x: crosshair.verticalX, y: state.volumePlotFrame.maxY))
        ctx.strokePath()
        ctx.restoreGState()

        let pillH: CGFloat = 14
        let pillY = min(max(crosshair.horizontalY - pillH * 0.5, state.mainPlotFrame.minY), state.mainPlotFrame.maxY - pillH)
        drawLabelBox(ctx: ctx, rect: CGRect(x: state.mainPlotFrame.minX + 2, y: pillY, width: 52, height: pillH), text: crosshair.priceLabelText)
        drawLabelBox(ctx: ctx, rect: CGRect(x: state.mainPlotFrame.maxX - 58, y: pillY, width: 56, height: pillH), text: crosshair.percentLabelText)

        let timeW: CGFloat = 100
        let timeX = min(max(crosshair.verticalX - timeW * 0.5, state.timeAxisRect.minX), state.timeAxisRect.maxX - timeW)
        drawLabelBox(ctx: ctx, rect: CGRect(x: timeX, y: state.timeAxisRect.minY + 1, width: timeW, height: 14), text: crosshair.timeLabelText)

        let pt = crosshair.point
        let content = makeIntradaySidebarContent(
            point: pt,
            previousClose: state.previousClose,
            mainChartMidX: state.mainPlotFrame.midX,
            sanitizer: sanitizer
        )
        drawSidebar(ctx: ctx, content: content, panelFrame: state.mainPlotFrame)
    }

    private func drawIntradaySyncedCrosshair(
        ctx: CGContext,
        state: IntradayRenderState,
        syncedX: CGFloat,
        palette: UIChartPalette
    ) {
        ctx.saveGState()
        palette.syncedCrosshairLine.setStroke()
        ctx.setLineWidth(CrosshairLayout.lineWidthPt)
        ctx.setLineDash(phase: 0, lengths: [4, 3])
        ctx.move(to: CGPoint(x: syncedX, y: state.mainPlotFrame.minY))
        ctx.addLine(to: CGPoint(x: syncedX, y: state.volumePlotFrame.maxY))
        ctx.strokePath()
        ctx.setLineDash(phase: 0, lengths: [])
        ctx.restoreGState()

        if let timeLabel = state.syncedTimeLabel {
            let timeW: CGFloat = 100
            let timeX = min(max(syncedX - timeW * 0.5, state.timeAxisRect.minX), state.timeAxisRect.maxX - timeW)
            drawLabelBox(
                ctx: ctx,
                rect: CGRect(x: timeX, y: state.timeAxisRect.minY + 1, width: timeW, height: 14),
                text: timeLabel,
                textColor: palette.syncedCrosshairTimeLabelText
            )
        }
    }

    private func makeIntradaySidebarContent(
        point: IntradayPoint,
        previousClose: Double,
        mainChartMidX: CGFloat,
        sanitizer: DisplayTextSanitizer
    ) -> CrosshairSidebarContent {
        let candle = KLineCandle(
            period: .m1,
            datetime: point.datetime,
            open: point.close,
            high: point.close,
            low: point.close,
            close: point.close,
            volume: point.volume,
            amount: point.amount,
            ma66: nil, bollUpper: nil, bollMid: nil, bollLower: nil,
            macdDiff: nil, macdDea: nil, macdBar: nil,
            globalIndex: point.globalTick,
            endGlobalIndex: point.globalTick
        )
        let base = CrosshairSidebarContent.make(
            candle: candle,
            previousClose: previousClose,
            cursorPrice: point.close,
            snappedX: point.x,
            mainChartMidX: mainChartMidX,
            cursorReadingOverride: nil,
            chartSkin: renderState.chartSkin,
            copySanitizationMode: copySanitizationMode
        )
        let vwapColor: CrosshairSidebarContent.ValueColor = point.vwap > previousClose
            ? .up
            : (point.vwap < previousClose ? .down : .flat)
        var rows: [CrosshairSidebarContent.Row] = [
            CrosshairSidebarContent.Row(label: sanitizer.intradayPriceLabel, value: String(format: "%.2f", point.close), color: base.cursorPriceColor),
            CrosshairSidebarContent.Row(label: sanitizer.intradayVwapLabel, value: String(format: "%.2f", point.vwap), color: vwapColor),
        ]
        // Keep 涨跌, 涨跌幅, 成交量, 成交额 rows from CrosshairSidebarContent
        rows.append(contentsOf: base.rows.dropFirst(4))
        return CrosshairSidebarContent(
            cursorPriceText: base.cursorPriceText,
            cursorPriceColor: base.cursorPriceColor,
            dateText: base.dateText,
            timeText: base.timeText,
            rows: rows,
            dock: base.dock
        )
    }

    private func drawAxisText(
        _ text: String,
        at origin: CGPoint,
        font: UIFont,
        color: UIColor,
        align: NSTextAlignment,
        maxWidth: CGFloat
    ) {
        let para = NSMutableParagraphStyle()
        para.alignment = align
        para.lineBreakMode = .byTruncatingTail
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: para,
        ]
        (text as NSString).draw(in: CGRect(x: origin.x, y: origin.y, width: maxWidth, height: 12), withAttributes: attrs)
    }
}
#endif
