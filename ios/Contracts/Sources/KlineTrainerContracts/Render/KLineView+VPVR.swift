#if canImport(UIKit)
import CoreGraphics
import UIKit

extension KLineView {

    func drawVpvr(ctx: CGContext, state: KLineRenderState, scale: CGFloat) {
        guard state.intradayState == nil,
              let vpvr = state.vpvrState,
              vpvr.maxBucketVolume > 0,
              !vpvr.buckets.isEmpty else {
            return
        }
        let plotRect = state.viewport.mainChartFrame
        guard plotRect.width >= 60, plotRect.height >= 40 else {
            return
        }

        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.clip(to: plotRect)

        let palette = currentPalette
        let mapper = CoordinateMapper(viewport: state.viewport, displayScale: scale)
        let bandMaxWidth = min(plotRect.width * 0.24, 96.0)
        let bandMinX = plotRect.maxX - bandMaxWidth
        let hairline = 1.0 / max(1.0, scale)

        let rawVahY = mapper.priceToY(vpvr.vahPrice)
        let rawValY = mapper.priceToY(vpvr.valPrice)
        let rawPocY = mapper.priceToY(vpvr.pocPrice)
        let clampedPocY = min(max(rawPocY, plotRect.minY + 1.0), plotRect.maxY - 1.0)

        let vaTopY: CGFloat
        let vaBottomY: CGFloat
        if abs(rawValY - rawVahY) < 4.0 {
            let centerY = min(max(clampedPocY, plotRect.minY + 2.0), plotRect.maxY - 2.0)
            vaTopY = centerY - 2.0
            vaBottomY = centerY + 2.0
        } else {
            vaTopY = min(rawVahY, rawValY)
            vaBottomY = max(rawVahY, rawValY)
        }

        // 1. VA70 region band fill & dashed boundary lines
        ctx.setFillColor(palette.vpvrVaBandFill.cgColor)
        ctx.fill(CGRect(x: bandMinX, y: vaTopY, width: bandMaxWidth, height: vaBottomY - vaTopY))

        ctx.setStrokeColor(palette.vpvrVaBoundaryLine.cgColor)
        ctx.setLineWidth(max(0.75, hairline))
        ctx.setLineDash(phase: 0, lengths: [3, 3])
        ctx.move(to: CGPoint(x: bandMinX, y: vaTopY))
        ctx.addLine(to: CGPoint(x: plotRect.maxX, y: vaTopY))
        ctx.move(to: CGPoint(x: bandMinX, y: vaBottomY))
        ctx.addLine(to: CGPoint(x: plotRect.maxX, y: vaBottomY))
        ctx.strokePath()
        ctx.setLineDash(phase: 0, lengths: [])

        // 2. Right-anchored horizontal volume buckets
        for bucket in vpvr.buckets {
            let totalVol = bucket.totalVolume
            guard totalVol > 0 else { continue }

            let rawTopY = mapper.priceToY(bucket.highPrice)
            let rawBottomY = mapper.priceToY(bucket.lowPrice)
            let barTopY: CGFloat
            let drawHeight: CGFloat
            if vpvr.buckets.count == 1 && abs(rawBottomY - rawTopY) < 4.0 {
                let centerY = min(max(clampedPocY, plotRect.minY + 2.0), plotRect.maxY - 2.0)
                barTopY = centerY - 2.0
                drawHeight = 4.0
            } else {
                let rawHeight = abs(rawBottomY - rawTopY)
                let gap: CGFloat = rawHeight > 2.5 ? 0.5 : 0.0
                barTopY = min(rawTopY, rawBottomY) + gap * 0.5
                drawHeight = max(1.0, rawHeight - gap)
            }

            let totalWidth = CGFloat(totalVol / vpvr.maxBucketVolume) * bandMaxWidth
            guard totalWidth > 0 else { continue }

            if bucket.index == vpvr.pocIndex {
                ctx.setFillColor(palette.vpvrPocBarFill.cgColor)
                ctx.fill(CGRect(x: plotRect.maxX - totalWidth, y: barTopY, width: totalWidth, height: drawHeight))
                continue
            }

            let isInVA = (vpvr.vaLowerIndex...vpvr.vaUpperIndex).contains(bucket.index)
            let alphaScale: CGFloat = isInVA ? 1.0 : palette.vpvrNonVaAlphaScale
            let downRatio = CGFloat(bucket.downVolume / totalVol)
            let downWidth = totalWidth * downRatio
            let upWidth = totalWidth - downWidth

            if downWidth > 0 {
                let downColor = scaledColor(palette.vpvrDownBarFill, scale: alphaScale)
                ctx.setFillColor(downColor.cgColor)
                ctx.fill(CGRect(x: plotRect.maxX - downWidth, y: barTopY, width: downWidth, height: drawHeight))
            }
            if upWidth > 0 {
                let upColor = scaledColor(palette.vpvrUpBarFill, scale: alphaScale)
                ctx.setFillColor(upColor.cgColor)
                ctx.fill(CGRect(x: plotRect.maxX - totalWidth, y: barTopY, width: upWidth, height: drawHeight))
            }
        }

        // 3. Crisp horizontal POC line across the right band
        ctx.setStrokeColor(palette.vpvrPocLine.cgColor)
        ctx.setLineWidth(1.5)
        ctx.move(to: CGPoint(x: bandMinX, y: clampedPocY))
        ctx.addLine(to: CGPoint(x: plotRect.maxX, y: clampedPocY))
        ctx.strokePath()
    }

    private func scaledColor(_ color: UIColor, scale: CGFloat) -> UIColor {
        guard abs(scale - 1.0) > 1e-6 else { return color }
        let baseAlpha = color.cgColor.alpha
        return color.withAlphaComponent(min(max(0.0, baseAlpha * scale), 1.0))
    }
}
#endif
