// Kline Trainer Swift Contracts — K 线 7 种非柱状形态 UIKit / CoreGraphics 渲染器
// 所有颜色与透明度均严格派生自 UIChartPalette，且直接写入目标 ctx（不依赖当前 UIKit context）。

#if canImport(UIKit)
import CoreGraphics
import UIKit

extension CandleGlyphUIKitRenderer {
    static func drawNonBarStyles(_ rc: RenderContext, style: CandleGlyphStyle) {
        switch style {
        case .extremeEnvelope:
            drawExtremeEnvelope(rc)
        case .openCloseRibbon:
            drawOpenCloseRibbon(rc)
        case .closeLineExtremeDots:
            drawCloseLineExtremeDots(rc)
        case .ecgPathLine:
            drawECGPathLine(rc)
        case .statisticalErrorBar:
            drawStatisticalErrorBars(rc)
        case .horizontalDash:
            drawHorizontalDashes(rc)
        case .directionalChevron:
            drawDirectionalChevrons(rc)
        default:
            break
        }
    }

    private static func drawExtremeEnvelope(_ rc: RenderContext) {
        let runs = CandleGlyphLayout.extremeEnvelopeRuns(for: rc.candles, mapper: rc.mapper)
        for run in runs where !run.samples.isEmpty {
            drawSingleEnvelopeRun(rc, samples: run.samples)
        }
    }

    private static func drawSingleEnvelopeRun(_ rc: RenderContext, samples: [ExtremeEnvelopeSample]) {
        let ctx = rc.ctx
        if samples.count == 1 {
            let s = samples[0]
            ctx.setStrokeColor(rc.palette.candleEnvelopeStroke.cgColor)
            ctx.setLineWidth(1.0)
            ctx.move(to: CGPoint(x: s.centerX, y: s.yHigh))
            ctx.addLine(to: CGPoint(x: s.centerX, y: s.yLow))
            ctx.strokePath()
            fillDot(
                ctx: ctx,
                center: CGPoint(x: s.centerX, y: s.yClose),
                radius: 2.0,
                color: s.isUpFromPrevious ? rc.upStroke : rc.downStroke
            )
            return
        }

        ctx.beginPath()
        ctx.move(to: CGPoint(x: samples[0].centerX, y: samples[0].yHigh))
        for s in samples.dropFirst() { ctx.addLine(to: CGPoint(x: s.centerX, y: s.yHigh)) }
        for s in samples.reversed() { ctx.addLine(to: CGPoint(x: s.centerX, y: s.yLow)) }
        ctx.closePath()
        ctx.setFillColor(rc.palette.candleEnvelopeFill.cgColor)
        ctx.fillPath()

        ctx.setStrokeColor(rc.palette.candleEnvelopeStroke.cgColor)
        ctx.setLineWidth(0.9)
        strokePolyline(ctx: ctx, samples: samples, ySelector: \.yHigh)
        strokePolyline(ctx: ctx, samples: samples, ySelector: \.yLow)

        let monochrome = rc.palette.usesMonochromeDistinction
        ctx.setLineWidth(1.9)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        for idx in 1..<samples.count {
            let prev = samples[idx - 1]
            let curr = samples[idx]
            ctx.setStrokeColor(curr.isUpFromPrevious ? rc.upStroke : rc.downStroke)
            if monochrome {
                ctx.setLineDash(phase: 0, lengths: curr.isUpFromPrevious ? [] : [3, 2])
            }
            ctx.move(to: CGPoint(x: prev.centerX, y: prev.yClose))
            ctx.addLine(to: CGPoint(x: curr.centerX, y: curr.yClose))
            ctx.strokePath()
        }
        if monochrome {
            ctx.setLineDash(phase: 0, lengths: [])
        }
    }

    private static func drawOpenCloseRibbon(_ rc: RenderContext) {
        let runs = CandleGlyphLayout.openCloseRibbonRuns(for: rc.candles, mapper: rc.mapper)
        let upSoft = rc.palette.candleUpStroke.withAlphaComponent(UIChartPalette.candleRibbonFillAlpha).cgColor
        let downSoft = rc.palette.candleDownStroke.withAlphaComponent(UIChartPalette.candleRibbonFillAlpha).cgColor
        let dotColor = rc.palette.candleSubtleDot.withAlphaComponent(UIChartPalette.candleSubtleExtremeDotAlpha).cgColor

        for run in runs where !run.samples.isEmpty {
            drawSingleRibbonRun(rc, samples: run.samples, upSoft: upSoft, downSoft: downSoft, dotColor: dotColor)
        }
    }

    private static func drawSingleRibbonRun(
        _ rc: RenderContext,
        samples: [OpenCloseRibbonSample],
        upSoft: CGColor,
        downSoft: CGColor,
        dotColor: CGColor
    ) {
        let ctx = rc.ctx
        if samples.count >= 2 {
            for idx in 1..<samples.count {
                let b0 = samples[idx - 1]
                let b1 = samples[idx]
                ctx.beginPath()
                ctx.move(to: CGPoint(x: b0.centerX, y: b0.yOpen))
                ctx.addLine(to: CGPoint(x: b1.centerX, y: b1.yOpen))
                ctx.addLine(to: CGPoint(x: b1.centerX, y: b1.yClose))
                ctx.addLine(to: CGPoint(x: b0.centerX, y: b0.yClose))
                ctx.closePath()
                ctx.setFillColor(b1.isUp ? upSoft : downSoft)
                ctx.fillPath()
            }
            ctx.saveGState()
            ctx.setStrokeColor(rc.palette.candleOpenReference.cgColor)
            ctx.setLineWidth(1.1)
            ctx.setLineDash(phase: 0, lengths: [3, 3])
            strokePolyline(ctx: ctx, samples: samples, ySelector: \.yOpen)
            ctx.restoreGState()

            let monochrome = rc.palette.usesMonochromeDistinction
            ctx.setLineWidth(1.8)
            ctx.setLineCap(.round)
            for idx in 1..<samples.count {
                let b0 = samples[idx - 1]
                let b1 = samples[idx]
                ctx.setStrokeColor(b1.isUp ? rc.upStroke : rc.downStroke)
                if monochrome {
                    ctx.setLineDash(phase: 0, lengths: b1.isUp ? [] : [3, 2])
                }
                ctx.move(to: CGPoint(x: b0.centerX, y: b0.yClose))
                ctx.addLine(to: CGPoint(x: b1.centerX, y: b1.yClose))
                ctx.strokePath()
            }
            if monochrome {
                ctx.setLineDash(phase: 0, lengths: [])
            }
        } else {
            let s = samples[0]
            fillDot(
                ctx: ctx,
                center: CGPoint(x: s.centerX, y: s.yClose),
                radius: 2.0,
                color: s.isUp ? rc.upStroke : rc.downStroke
            )
        }

        for s in samples {
            fillDot(ctx: ctx, center: CGPoint(x: s.centerX, y: s.yHigh), radius: s.extremeDotRadius, color: dotColor)
            fillDot(ctx: ctx, center: CGPoint(x: s.centerX, y: s.yLow), radius: s.extremeDotRadius, color: dotColor)
        }
    }

    private static func drawCloseLineExtremeDots(_ rc: RenderContext) {
        let ctx = rc.ctx
        let runs = CandleGlyphLayout.closeLineExtremeDotRuns(for: rc.candles, mapper: rc.mapper)
        let upDot = rc.palette.candleUpStroke.withAlphaComponent(UIChartPalette.candleExtremeScatterDotAlpha).cgColor
        let downDot = rc.palette.candleDownStroke.withAlphaComponent(UIChartPalette.candleExtremeScatterDotAlpha).cgColor

        let monochrome = rc.palette.usesMonochromeDistinction
        for run in runs where !run.samples.isEmpty {
            for s in run.samples {
                if monochrome && s.isBarUp {
                    strokeHollowDot(ctx: ctx, center: CGPoint(x: s.centerX, y: s.yHigh), radius: s.dotRadius,
                                  fill: rc.upFill, stroke: rc.upStroke)
                    strokeHollowDot(ctx: ctx, center: CGPoint(x: s.centerX, y: s.yLow), radius: s.dotRadius,
                                  fill: rc.upFill, stroke: rc.upStroke)
                } else {
                    let dotColor = s.isBarUp ? upDot : downDot
                    fillDot(ctx: ctx, center: CGPoint(x: s.centerX, y: s.yHigh), radius: s.dotRadius, color: dotColor)
                    fillDot(ctx: ctx, center: CGPoint(x: s.centerX, y: s.yLow), radius: s.dotRadius, color: dotColor)
                }
            }
            if run.samples.count == 1 {
                let s = run.samples[0]
                fillDot(
                    ctx: ctx,
                    center: CGPoint(x: s.centerX, y: s.yClose),
                    radius: max(1.8, s.dotRadius * 1.2),
                    color: s.isBarUp ? rc.upStroke : rc.downStroke
                )
                continue
            }
            ctx.setLineWidth(1.85)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            for idx in 1..<run.samples.count {
                let prev = run.samples[idx - 1]
                let curr = run.samples[idx]
                ctx.setStrokeColor(curr.isUpFromPrevious ? rc.upStroke : rc.downStroke)
                if monochrome {
                    ctx.setLineDash(phase: 0, lengths: curr.isUpFromPrevious ? [] : [3, 2])
                }
                ctx.move(to: CGPoint(x: prev.centerX, y: prev.yClose))
                ctx.addLine(to: CGPoint(x: curr.centerX, y: curr.yClose))
                ctx.strokePath()
            }
            if monochrome {
                ctx.setLineDash(phase: 0, lengths: [])
            }
        }
    }

    private static func drawECGPathLine(_ rc: RenderContext) {
        let ctx = rc.ctx
        let monochrome = rc.palette.usesMonochromeDistinction
        ctx.setLineWidth(1.35)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        CandleGlyphLayout.forEachECGPathBar(for: rc.candles, mapper: rc.mapper) { bar in
            ctx.setStrokeColor(bar.isUp ? rc.upStroke : rc.downStroke)
            if monochrome {
                ctx.setLineDash(phase: 0, lengths: bar.isUp ? [] : [3, 2])
            }
            if let prevClose = bar.previousCloseEnd {
                ctx.move(to: prevClose)
                ctx.addLine(to: bar.openPoint)
            } else {
                ctx.move(to: bar.openPoint)
            }
            ctx.addLine(to: bar.firstExtremePoint)
            ctx.addLine(to: bar.secondExtremePoint)
            ctx.addLine(to: bar.closePoint)
            ctx.strokePath()
        }
    }

    private static func drawStatisticalErrorBars(_ rc: RenderContext) {
        let ctx = rc.ctx
        let bgColor = rc.palette.background.cgColor
        let upSpine = rc.palette.candleUpStroke.withAlphaComponent(UIChartPalette.candleErrorBarSpineAlpha).cgColor
        let downSpine = rc.palette.candleDownStroke.withAlphaComponent(UIChartPalette.candleErrorBarSpineAlpha).cgColor
        let upOpen = rc.palette.candleUpStroke.withAlphaComponent(UIChartPalette.candleErrorBarOpenAlpha).cgColor
        let downOpen = rc.palette.candleDownStroke.withAlphaComponent(UIChartPalette.candleErrorBarOpenAlpha).cgColor

        let monochrome = rc.palette.usesMonochromeDistinction
        CandleGlyphLayout.forEachStatisticalErrorBarGlyph(for: rc.candles, mapper: rc.mapper) { glyph in
            ctx.setStrokeColor(glyph.isUp ? upSpine : downSpine)
            ctx.setLineWidth(1.0)
            if monochrome {
                ctx.setLineDash(phase: 0, lengths: glyph.isUp ? [] : [3, 2])
            }
            ctx.move(to: glyph.spine.start); ctx.addLine(to: glyph.spine.end)
            ctx.move(to: glyph.topCap.start); ctx.addLine(to: glyph.topCap.end)
            ctx.move(to: glyph.bottomCap.start); ctx.addLine(to: glyph.bottomCap.end)
            ctx.strokePath()
            if monochrome {
                ctx.setLineDash(phase: 0, lengths: [])
            }

            let openRect = CGRect(
                x: glyph.openCenter.x - glyph.openRadius,
                y: glyph.openCenter.y - glyph.openRadius,
                width: glyph.openRadius * 2,
                height: glyph.openRadius * 2
            )
            ctx.setFillColor(bgColor)
            ctx.fillEllipse(in: openRect)
            ctx.setStrokeColor(glyph.isUp ? upOpen : downOpen)
            ctx.strokeEllipse(in: openRect)

            let d = glyph.diamondRadius
            let c = glyph.closeCenter
            ctx.beginPath()
            ctx.move(to: CGPoint(x: c.x, y: c.y - d))
            ctx.addLine(to: CGPoint(x: c.x + d, y: c.y))
            ctx.addLine(to: CGPoint(x: c.x, y: c.y + d))
            ctx.addLine(to: CGPoint(x: c.x - d, y: c.y))
            ctx.closePath()
            ctx.setFillColor(glyph.isUp ? rc.upStroke : rc.downStroke)
            ctx.fillPath()
        }
    }

    private static func drawHorizontalDashes(_ rc: RenderContext) {
        let ctx = rc.ctx
        let dotColor = rc.palette.candleSubtleDot.withAlphaComponent(UIChartPalette.candleHorizontalDashDotAlpha).cgColor
        let openColor = rc.palette.candleOpenReference.withAlphaComponent(UIChartPalette.candleHorizontalDashOpenAlpha).cgColor
        ctx.setLineCap(.round)

        let monochrome = rc.palette.usesMonochromeDistinction
        CandleGlyphLayout.forEachHorizontalDashGlyph(for: rc.candles, mapper: rc.mapper) { glyph in
            fillDot(ctx: ctx, center: glyph.highDotCenter, radius: glyph.dotRadius, color: dotColor)
            fillDot(ctx: ctx, center: glyph.lowDotCenter, radius: glyph.dotRadius, color: dotColor)

            ctx.setStrokeColor(openColor)
            ctx.setLineWidth(1.2)
            ctx.setLineDash(phase: 0, lengths: [])
            ctx.move(to: glyph.openDash.start)
            ctx.addLine(to: glyph.openDash.end)
            ctx.strokePath()

            ctx.setStrokeColor(glyph.isUp ? rc.upStroke : rc.downStroke)
            ctx.setLineWidth(glyph.closeLineWidth)
            if monochrome {
                ctx.setLineDash(phase: 0, lengths: glyph.isUp ? [] : [3, 2])
            }
            ctx.move(to: glyph.closeDash.start)
            ctx.addLine(to: glyph.closeDash.end)
            ctx.strokePath()
        }
    }

    private static func drawDirectionalChevrons(_ rc: RenderContext) {
        let ctx = rc.ctx
        let dotColor = rc.palette.candleSubtleDot.withAlphaComponent(UIChartPalette.candleChevronDotAlpha).cgColor
        let upChevron = rc.palette.candleUpStroke.withAlphaComponent(UIChartPalette.candleChevronStrokeAlpha).cgColor
        let downChevron = rc.palette.candleDownStroke.withAlphaComponent(UIChartPalette.candleChevronStrokeAlpha).cgColor
        let monochrome = rc.palette.usesMonochromeDistinction
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        CandleGlyphLayout.forEachDirectionalChevronGlyph(for: rc.candles, mapper: rc.mapper) { glyph in
            fillDot(ctx: ctx, center: glyph.highDotCenter, radius: glyph.dotRadius, color: dotColor)
            fillDot(ctx: ctx, center: glyph.lowDotCenter, radius: glyph.dotRadius, color: dotColor)

            ctx.setStrokeColor(glyph.isUp ? upChevron : downChevron)
            ctx.setLineWidth(glyph.lineWidth)
            if monochrome {
                ctx.setLineDash(phase: 0, lengths: glyph.isUp ? [] : [3, 2])
            }
            ctx.move(to: glyph.leftPoint)
            ctx.addLine(to: glyph.tipPoint)
            ctx.addLine(to: glyph.rightPoint)
            ctx.strokePath()
        }
    }

    private static func strokeHollowDot(
        ctx: CGContext,
        center: CGPoint,
        radius: CGFloat,
        fill: CGColor,
        stroke: CGColor
    ) {
        let rect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        ctx.setFillColor(fill)
        ctx.fillEllipse(in: rect)
        ctx.setStrokeColor(stroke)
        ctx.setLineWidth(0.9)
        ctx.strokeEllipse(in: rect)
    }

    private static func fillDot(ctx: CGContext, center: CGPoint, radius: CGFloat, color: CGColor) {
        ctx.setFillColor(color)
        ctx.fillEllipse(in: CGRect(
            x: center.x - radius,
            y: center.y - radius,
            width: radius * 2,
            height: radius * 2
        ))
    }

    private static func strokePolyline(
        ctx: CGContext,
        samples: [ExtremeEnvelopeSample],
        ySelector: KeyPath<ExtremeEnvelopeSample, CGFloat>
    ) {
        guard let first = samples.first else { return }
        ctx.move(to: CGPoint(x: first.centerX, y: first[keyPath: ySelector]))
        for s in samples.dropFirst() {
            ctx.addLine(to: CGPoint(x: s.centerX, y: s[keyPath: ySelector]))
        }
        ctx.strokePath()
    }

    private static func strokePolyline(
        ctx: CGContext,
        samples: [OpenCloseRibbonSample],
        ySelector: KeyPath<OpenCloseRibbonSample, CGFloat>
    ) {
        guard let first = samples.first else { return }
        ctx.move(to: CGPoint(x: first.centerX, y: first[keyPath: ySelector]))
        for s in samples.dropFirst() {
            ctx.addLine(to: CGPoint(x: s.centerX, y: s[keyPath: ySelector]))
        }
        ctx.strokePath()
    }
}
#endif
