// Kline Trainer Swift Contracts — 副图 7 种形态 UIKit / CoreGraphics 渲染器
// 所有颜色均派生自 UIChartPalette / IndicatorColorRole，严禁硬编码固定 RGB 字面量；
// 不在循环内分配 CGGradient 等重对象以严守 120Hz 渲染性能。

#if canImport(UIKit)
import CoreGraphics
import UIKit

enum SubChartBarUIKitRenderer {
    static func draw(
        ctx: CGContext,
        slot: SubChartRenderData,
        style: SubChartBarStyle,
        palette: UIChartPalette,
        scheme: AppColorScheme,
        skin: AppChartSkin = .default,
        displayScale: CGFloat
    ) {
        guard !slot.bars.isEmpty, slot.plotFrame.width > 0, slot.plotFrame.height > 0 else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }

        switch style {
        case .classicBars:
            drawClassicBars(ctx: ctx, bars: slot.bars, palette: palette, scheme: scheme, skin: skin)
        case .tightGaplessBars:
            drawRectList(
                ctx: ctx,
                rects: SubChartBarLayout.tightGaplessRects(
                    bars: slot.bars, plotFrame: slot.plotFrame, zeroLineY: slot.zeroLineY, displayScale: displayScale
                ),
                palette: palette,
                scheme: scheme,
                skin: skin
            )
        case .gaplessStepArea:
            drawGaplessStepArea(ctx: ctx, slot: slot, palette: palette, scheme: scheme, skin: skin, displayScale: displayScale)
        case .continuousMountain:
            drawContinuousMountain(ctx: ctx, slot: slot, palette: palette, scheme: scheme, skin: skin, displayScale: displayScale)
        case .symmetricZeroWave:
            drawSymmetricZeroWave(ctx: ctx, slot: slot, palette: palette, scheme: scheme, skin: skin, displayScale: displayScale)
        case .compactHeatmapStrip:
            drawRectList(
                ctx: ctx,
                rects: SubChartBarLayout.heatmapCells(
                    bars: slot.bars, plotFrame: slot.plotFrame, zeroLineY: slot.zeroLineY, displayScale: displayScale
                ),
                palette: palette,
                scheme: scheme,
                skin: skin,
                isHeatmap: true
            )
        case .lollipopPins:
            drawLollipopPins(ctx: ctx, slot: slot, palette: palette, scheme: scheme, skin: skin, displayScale: displayScale)
        }
    }

    static func resolveUIColor(
        for role: IndicatorColorRole,
        palette: UIChartPalette,
        scheme: AppColorScheme,
        skin: AppChartSkin = .default
    ) -> UIColor {
        switch role {
        case .candleUp: return palette.candleUpStroke
        case .candleDown: return palette.candleDownStroke
        case .macdBarPositive: return palette.macdBarPositive
        case .macdBarNegative: return palette.macdBarNegative
        default: return IndicatorColorPalette.uiColor(role.rgba(for: scheme, skin: skin))
        }
    }

    private static func isPositiveRole(_ role: IndicatorColorRole) -> Bool {
        role == .candleUp || role == .macdBarPositive
    }

    private static func isNegativeRole(_ role: IndicatorColorRole) -> Bool {
        role == .candleDown || role == .macdBarNegative
    }

    private static func drawClassicBars(
        ctx: CGContext,
        bars: [SubChartBarItem],
        palette: UIChartPalette,
        scheme: AppColorScheme,
        skin: AppChartSkin
    ) {
        let monochrome = palette.usesMonochromeDistinction
        for bar in SubChartBarLayout.classicRects(from: bars) {
            if monochrome && isPositiveRole(bar.colorRole) {
                drawHollowInkRect(ctx: ctx, rect: bar.rect, fill: palette.candleUpFill.cgColor, stroke: palette.candleUpStroke.cgColor)
            } else if monochrome && isNegativeRole(bar.colorRole) {
                ctx.setFillColor(palette.candleDownFill.cgColor)
                ctx.fill(bar.rect)
            } else {
                ctx.setFillColor(resolveUIColor(for: bar.colorRole, palette: palette, scheme: scheme, skin: skin).cgColor)
                ctx.fill(bar.rect)
            }
        }
    }

    private static func drawHollowInkRect(
        ctx: CGContext,
        rect: CGRect,
        fill: CGColor,
        stroke: CGColor
    ) {
        let inset = rect.insetBy(dx: 0.5, dy: 0.5)
        guard inset.width > 0, inset.height > 0 else {
            ctx.setFillColor(stroke)
            ctx.fill(rect)
            return
        }
        ctx.setFillColor(fill)
        ctx.fill(rect)
        ctx.setStrokeColor(stroke)
        ctx.setLineWidth(1.0)
        ctx.stroke(inset)
    }

    private static func drawRectList(
        ctx: CGContext,
        rects: [SubChartGaplessRect],
        palette: UIChartPalette,
        scheme: AppColorScheme,
        skin: AppChartSkin,
        isHeatmap: Bool = false
    ) {
        var cachedBase: [IndicatorColorRole: UIColor] = [:]
        let monochrome = palette.usesMonochromeDistinction
        for item in rects {
            if monochrome && isPositiveRole(item.colorRole) {
                if isHeatmap || item.rect.width >= 2.0 {
                    drawHollowInkRect(
                        ctx: ctx,
                        rect: item.rect,
                        fill: palette.candleUpFill.cgColor,
                        stroke: palette.candleUpStroke.withAlphaComponent(CGFloat(item.alpha)).cgColor
                    )
                    continue
                }
            } else if monochrome && isNegativeRole(item.colorRole) {
                ctx.setFillColor(palette.candleDownFill.withAlphaComponent(CGFloat(item.alpha)).cgColor)
                ctx.fill(item.rect)
                continue
            }
            let base: UIColor
            if let hit = cachedBase[item.colorRole] {
                base = hit
            } else {
                let resolved = resolveUIColor(for: item.colorRole, palette: palette, scheme: scheme, skin: skin)
                cachedBase[item.colorRole] = resolved
                base = resolved
            }
            ctx.setFillColor(base.withAlphaComponent(CGFloat(item.alpha)).cgColor)
            ctx.fill(item.rect)
        }
    }

    private static func drawGaplessStepArea(
        ctx: CGContext,
        slot: SubChartRenderData,
        palette: UIChartPalette,
        scheme: AppColorScheme,
        skin: AppChartSkin,
        displayScale: CGFloat
    ) {
        let runs = SubChartBarLayout.gaplessStepRuns(
            bars: slot.bars, plotFrame: slot.plotFrame, zeroLineY: slot.zeroLineY, displayScale: displayScale
        )
        guard !runs.isEmpty else { return }

        if slot.zeroLineY != nil {
            let posFill = palette.macdBarPositive.withAlphaComponent(CGFloat(SubChartBarAlpha.bipolarSoftFill)).cgColor
            let negFill = palette.macdBarNegative.withAlphaComponent(CGFloat(SubChartBarAlpha.bipolarSoftFill)).cgColor
            for run in runs {
                fillPolygon(ctx: ctx, points: run.positivePolygonPoints, color: posFill)
                fillPolygon(ctx: ctx, points: run.negativePolygonPoints, color: negFill)
                strokeStepSegments(
                    ctx: ctx, segments: run.segments, lineWidth: 1.15, uniformColor: nil,
                    palette: palette, scheme: scheme, skin: skin
                )
            }
            return
        }

        let gradient = makeVerticalSoftGradient(topColor: palette.subChartNeutralSoft, bottomColor: palette.background)
        for run in runs {
            fillPolygonGradient(
                ctx: ctx, points: run.polygonPoints, plotFrame: slot.plotFrame,
                gradient: gradient, fallback: palette.subChartNeutralSoft.cgColor
            )
            strokeStepSegments(
                ctx: ctx,
                segments: run.segments,
                lineWidth: 1.25,
                uniformColor: palette.subChartNeutralStroke.cgColor,
                palette: palette,
                scheme: scheme,
                skin: skin
            )
        }
    }

    private static func drawContinuousMountain(
        ctx: CGContext,
        slot: SubChartRenderData,
        palette: UIChartPalette,
        scheme: AppColorScheme,
        skin: AppChartSkin,
        displayScale: CGFloat
    ) {
        let runs = SubChartBarLayout.continuousMountainRuns(
            bars: slot.bars, plotFrame: slot.plotFrame, zeroLineY: slot.zeroLineY, displayScale: displayScale
        )
        guard !runs.isEmpty else { return }

        if let zeroY = slot.zeroLineY, zeroY.isFinite {
            let fillAlpha = CGFloat(SubChartBarAlpha.bipolarSoftFill * SubChartBarAlpha.mountainStroke)
            let posFill = palette.macdBarPositive.withAlphaComponent(fillAlpha).cgColor
            let negFill = palette.macdBarNegative.withAlphaComponent(fillAlpha).cgColor
            for run in runs {
                if run.topSegments.isEmpty, let pt = run.polygonPoints.dropFirst().first {
                    let color = pt.y <= zeroY ? posFill : negFill
                    ctx.setFillColor(color)
                    ctx.fill(CGRect(x: pt.x - 1.0, y: min(pt.y, zeroY), width: 2.0, height: max(1.0, abs(pt.y - zeroY))))
                    continue
                }
                fillPolygon(ctx: ctx, points: run.positivePolygonPoints, color: posFill)
                fillPolygon(ctx: ctx, points: run.negativePolygonPoints, color: negFill)
                strokeMountainSegments(
                    ctx: ctx, segments: run.topSegments, lineWidth: 1.25,
                    alpha: CGFloat(SubChartBarAlpha.mountainStroke), palette: palette, scheme: scheme, skin: skin
                )
            }
            return
        }

        let gradient = makeVerticalSoftGradient(topColor: palette.subChartNeutralSoft, bottomColor: palette.background)
        let strokeAlpha = CGFloat(SubChartBarAlpha.mountainStroke)
        for run in runs {
            if run.topSegments.isEmpty, let pt = run.polygonPoints.dropFirst().first {
                ctx.setFillColor(palette.subChartNeutralStroke.withAlphaComponent(strokeAlpha).cgColor)
                ctx.fill(CGRect(x: pt.x - 1.0, y: pt.y, width: 2.0, height: max(1.0, slot.plotFrame.maxY - pt.y)))
                continue
            }
            fillPolygonGradient(
                ctx: ctx, points: run.polygonPoints, plotFrame: slot.plotFrame,
                gradient: gradient, fallback: palette.subChartNeutralSoft.cgColor
            )
            strokeMountainSegments(
                ctx: ctx, segments: run.topSegments, lineWidth: 1.5, alpha: strokeAlpha, palette: palette, scheme: scheme, skin: skin
            )
        }
    }

    private static func drawSymmetricZeroWave(
        ctx: CGContext,
        slot: SubChartRenderData,
        palette: UIChartPalette,
        scheme: AppColorScheme,
        skin: AppChartSkin,
        displayScale: CGFloat
    ) {
        let runs = SubChartBarLayout.symmetricZeroWaveRuns(
            bars: slot.bars, plotFrame: slot.plotFrame, zeroLineY: slot.zeroLineY, displayScale: displayScale
        )
        guard !runs.isEmpty else { return }

        if slot.zeroLineY != nil {
            let posFill = palette.macdBarPositive.withAlphaComponent(CGFloat(SubChartBarAlpha.symWaveBipolarFill)).cgColor
            let negFill = palette.macdBarNegative.withAlphaComponent(CGFloat(SubChartBarAlpha.symWaveBipolarFill)).cgColor
            for run in runs {
                fillPolygon(ctx: ctx, points: run.bipolarPositivePoints, color: posFill)
                fillPolygon(ctx: ctx, points: run.bipolarNegativePoints, color: negFill)
                strokeMountainSegments(
                    ctx: ctx, segments: run.bipolarContourSegments, lineWidth: 1.25, alpha: 1.0,
                    palette: palette, scheme: scheme, skin: skin
                )
            }
            return
        }

        let midY = slot.plotFrame.midY
        ctx.setStrokeColor(palette.subChartZeroLine.cgColor)
        ctx.setLineWidth(1.0)
        ctx.move(to: CGPoint(x: slot.plotFrame.minX, y: midY))
        ctx.addLine(to: CGPoint(x: slot.plotFrame.maxX, y: midY))
        ctx.strokePath()

        let strokeAlpha = CGFloat(SubChartBarAlpha.mountainStroke)
        for run in runs {
            fillPolygon(ctx: ctx, points: run.unipolarBandPoints, color: palette.subChartNeutralSoft.cgColor)
            strokeMountainSegments(
                ctx: ctx, segments: run.unipolarUpperSegments, lineWidth: 1.25, alpha: strokeAlpha,
                palette: palette, scheme: scheme, skin: skin
            )
            strokeMountainSegments(
                ctx: ctx, segments: run.unipolarLowerSegments, lineWidth: 1.25, alpha: strokeAlpha,
                palette: palette, scheme: scheme, skin: skin
            )
        }
    }

    private static func drawLollipopPins(
        ctx: CGContext,
        slot: SubChartRenderData,
        palette: UIChartPalette,
        scheme: AppColorScheme,
        skin: AppChartSkin,
        displayScale: CGFloat
    ) {
        let pins = SubChartBarLayout.lollipopPins(
            bars: slot.bars, plotFrame: slot.plotFrame, zeroLineY: slot.zeroLineY, displayScale: displayScale
        )
        let stemAlpha = CGFloat(SubChartBarAlpha.lollipopStem)
        let headAlpha = CGFloat(SubChartBarAlpha.lollipopHead)
        let monochrome = palette.usesMonochromeDistinction
        ctx.setLineWidth(1.0)

        for pin in pins {
            let baseColor = resolveUIColor(for: pin.colorRole, palette: palette, scheme: scheme, skin: skin)
            ctx.setStrokeColor(baseColor.withAlphaComponent(stemAlpha).cgColor)
            ctx.move(to: pin.stemStart)
            ctx.addLine(to: pin.stemEnd)
            ctx.strokePath()

            let r = pin.headRadius
            let headRect = CGRect(x: pin.headCenter.x - r, y: pin.headCenter.y - r, width: r * 2, height: r * 2)
            if monochrome && isPositiveRole(pin.colorRole) {
                ctx.setFillColor(palette.candleUpFill.cgColor)
                ctx.fillEllipse(in: headRect)
                ctx.setStrokeColor(palette.candleUpStroke.withAlphaComponent(headAlpha).cgColor)
                ctx.setLineWidth(1.0)
                ctx.strokeEllipse(in: headRect)
            } else {
                ctx.setFillColor(baseColor.withAlphaComponent(headAlpha).cgColor)
                ctx.fillEllipse(in: headRect)
            }
        }
    }
}

// MARK: - 共享路径与渐变辅助

private extension SubChartBarUIKitRenderer {
    static func makeVerticalSoftGradient(topColor: UIColor, bottomColor: UIColor) -> CGGradient? {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let faded = bottomColor.withAlphaComponent(0.02).cgColor
        return CGGradient(colorsSpace: colorSpace, colors: [topColor.cgColor, faded] as CFArray, locations: [0.0, 1.0])
    }

    static func fillPolygon(ctx: CGContext, points: [CGPoint], color: CGColor) {
        guard points.count >= 3 else { return }
        ctx.beginPath()
        ctx.move(to: points[0])
        for pt in points.dropFirst() { ctx.addLine(to: pt) }
        ctx.closePath()
        ctx.setFillColor(color)
        ctx.fillPath()
    }

    static func fillPolygonGradient(
        ctx: CGContext,
        points: [CGPoint],
        plotFrame: CGRect,
        gradient: CGGradient?,
        fallback: CGColor
    ) {
        guard points.count >= 3 else { return }
        ctx.saveGState()
        ctx.beginPath()
        ctx.move(to: points[0])
        for pt in points.dropFirst() { ctx.addLine(to: pt) }
        ctx.closePath()
        ctx.clip()
        if let gradient {
            ctx.drawLinearGradient(
                gradient,
                start: CGPoint(x: plotFrame.midX, y: plotFrame.minY),
                end: CGPoint(x: plotFrame.midX, y: plotFrame.maxY),
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
        } else {
            ctx.setFillColor(fallback)
            ctx.fill(plotFrame)
        }
        ctx.restoreGState()
    }

    static func strokeStepSegments(
        ctx: CGContext,
        segments: [SubChartStepSegment],
        lineWidth: CGFloat,
        uniformColor: CGColor?,
        palette: UIChartPalette,
        scheme: AppColorScheme,
        skin: AppChartSkin = .default
    ) {
        let monochrome = palette.usesMonochromeDistinction
        ctx.setLineWidth(lineWidth)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        for seg in segments {
            let fg = uniformColor ?? resolveUIColor(for: seg.colorRole, palette: palette, scheme: scheme, skin: skin).cgColor
            ctx.setStrokeColor(fg)
            if monochrome {
                ctx.setLineDash(phase: 0, lengths: isNegativeRole(seg.colorRole) ? [3, 2] : [])
            }
            if let prevY = seg.prevTipY {
                ctx.move(to: CGPoint(x: seg.startX, y: prevY))
                ctx.addLine(to: CGPoint(x: seg.startX, y: seg.tipY))
            } else {
                ctx.move(to: CGPoint(x: seg.startX, y: seg.tipY))
            }
            ctx.addLine(to: CGPoint(x: seg.endX, y: seg.tipY))
            ctx.strokePath()
        }
    }

    static func strokeMountainSegments(
        ctx: CGContext,
        segments: [SubChartMountainSegment],
        lineWidth: CGFloat,
        alpha: CGFloat,
        palette: UIChartPalette,
        scheme: AppColorScheme,
        skin: AppChartSkin = .default
    ) {
        let monochrome = palette.usesMonochromeDistinction
        ctx.setLineWidth(lineWidth)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        var cachedColors: [IndicatorColorRole: CGColor] = [:]
        for seg in segments {
            let fg: CGColor
            if let hit = cachedColors[seg.colorRole] {
                fg = hit
            } else {
                let resolved = resolveUIColor(for: seg.colorRole, palette: palette, scheme: scheme, skin: skin)
                    .withAlphaComponent(alpha)
                    .cgColor
                cachedColors[seg.colorRole] = resolved
                fg = resolved
            }
            ctx.setStrokeColor(fg)
            if monochrome {
                ctx.setLineDash(phase: 0, lengths: isNegativeRole(seg.colorRole) ? [3, 2] : [])
            }
            ctx.move(to: seg.start)
            ctx.addLine(to: seg.end)
            ctx.strokePath()
        }
    }
}
#endif
