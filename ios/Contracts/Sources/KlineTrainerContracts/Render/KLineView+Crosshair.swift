// Kline Trainer Swift Contracts — C5 十字光标渲染（UIKit 薄层）
// Spec: kline_trainer_modules_v1.4.md §C5 L1298-1313
//
// 几何/字符串在 CrosshairLayout.swift（平台无关）；本文件只做 UIKit 描边 + 框 + 文本。
// 签名保 spec 字面 3-arg per plan D1：通过 self.renderState.visibleCandles + self.traitCollection
// 派生 candles 与 mapper（KLineView 是 final class，extension 可访问 self）。不改 spec、不改 KLineView.swift 派发点。
// 守卫（point==nil / frame 外 / 空切片）统一由 CrosshairLayout.resolve 返回 nil 处理。竖线吸附最近蜡烛中心。

#if canImport(UIKit)
import UIKit
import CoreGraphics

extension KLineView {
    /// 顺位5 十字光标：point != nil 时画主控完整大十字星；point == nil 且存在 syncedCrosshair 时画联动屏同步竖线+区间带+OHLC卡。
    func drawCrosshair(ctx: CGContext, at point: CGPoint?, viewport: ChartViewport) {
        guard let point else {
            drawSyncedCrosshair(ctx: ctx, viewport: viewport)
            return
        }
        let mapper = CoordinateMapper(viewport: viewport,
                                      displayScale: self.traitCollection.displayScale)
        let candles = self.renderState.visibleCandles
        let frames = self.renderState.frames
        let subCharts = self.renderState.subCharts
        guard let resolved = CrosshairLayout.resolve(at: point, mapper: mapper,
                                                     candles: candles, frames: frames,
                                                     subCharts: subCharts) else { return }

        ctx.saveGState()
        defer { ctx.restoreGState() }

        currentPalette.text.withAlphaComponent(CrosshairLayout.lineAlpha).setStroke()
        ctx.setLineWidth(CrosshairLayout.lineWidthPt)
        let lines = resolved.lines
        ctx.move(to: lines.horizontal.from); ctx.addLine(to: lines.horizontal.to); ctx.strokePath()
        ctx.move(to: lines.vertical.from);   ctx.addLine(to: lines.vertical.to);   ctx.strokePath()

        drawLabelBox(ctx: ctx, rect: resolved.priceLabel.rect, text: resolved.priceLabel.text)
        drawLabelBox(ctx: ctx, rect: resolved.timeLabel.rect, text: resolved.timeLabel.text)

        // RFC-C 悬浮信息卡
        let p = point
        let snapped = candles[resolved.snappedIndex]
        // 前收：切片内取 candles[idx-1]；最左可见根(idx==startIndex)取切片外真实前收（codex R2-M）
        let prevClose: Double? = resolved.snappedIndex > candles.startIndex
            ? candles[resolved.snappedIndex - 1].close
            : self.renderState.previousCloseBeforeVisible
        let readingOverride: String? = {
            if case .subChart = resolved.hoverZone {
                return resolved.cursorReadingText
            }
            return nil
        }()
        let content = CrosshairSidebarContent.make(
            candle: snapped, previousClose: prevClose,
            cursorPrice: mapper.yToPrice(p.y),
            snappedX: resolved.lines.vertical.from.x,
            mainChartMidX: frames.mainChart.midX,
            cursorReadingOverride: readingOverride,
            chartSkin: renderState.chartSkin,
            copySanitizationMode: self.copySanitizationMode)
        drawSidebar(ctx: ctx, content: content, panelFrame: viewport.mainChartFrame)
    }

    /// WP-A4：大→小周期联动时，在网格之后、K线与副图之前绘制极淡纵向区间高亮带。
    func drawSyncedCrosshairHighlightBand(ctx: CGContext, viewport: ChartViewport) {
        guard renderState.crosshairPoint == nil,
              let synced = renderState.syncedCrosshair else { return }
        let mapper = CoordinateMapper(viewport: viewport,
                                      displayScale: self.traitCollection.displayScale)
        guard let resolved = CrosshairLayout.resolveSynced(
            target: synced,
            mapper: mapper,
            candles: renderState.visibleCandles,
            frames: renderState.frames,
            subCharts: renderState.subCharts
        ), let bandRect = resolved.highlightBandRect else { return }

        ctx.saveGState()
        defer { ctx.restoreGState() }
        currentPalette.syncedCrosshairHighlightBandFill.setFill()
        ctx.fill(bandRect)
        currentPalette.syncedCrosshairHighlightBandBorder.setStroke()
        ctx.setLineWidth(0.5)
        ctx.move(to: CGPoint(x: bandRect.minX, y: bandRect.minY))
        ctx.addLine(to: CGPoint(x: bandRect.minX, y: bandRect.maxY))
        ctx.move(to: CGPoint(x: bandRect.maxX, y: bandRect.minY))
        ctx.addLine(to: CGPoint(x: bandRect.maxX, y: bandRect.maxY))
        ctx.strokePath()
    }

    /// WP-A4：联动屏仅画贯穿主+副图的虚线竖线、底部时间标签与实时联动 OHLC 信息卡（不画横线与自由价签）。
    private func drawSyncedCrosshair(ctx: CGContext, viewport: ChartViewport) {
        guard renderState.crosshairPoint == nil,
              let synced = renderState.syncedCrosshair else { return }
        let mapper = CoordinateMapper(viewport: viewport,
                                      displayScale: self.traitCollection.displayScale)
        let candles = self.renderState.visibleCandles
        let frames = self.renderState.frames
        guard let resolved = CrosshairLayout.resolveSynced(
            target: synced,
            mapper: mapper,
            candles: candles,
            frames: frames,
            subCharts: self.renderState.subCharts
        ) else { return }

        ctx.saveGState()
        defer { ctx.restoreGState() }
        currentPalette.syncedCrosshairLine.setStroke()
        ctx.setLineWidth(CrosshairLayout.lineWidthPt)
        ctx.setLineDash(phase: 0, lengths: [4, 3])
        ctx.move(to: resolved.verticalLine.from)
        ctx.addLine(to: resolved.verticalLine.to)
        ctx.strokePath()
        ctx.setLineDash(phase: 0, lengths: [])

        drawLabelBox(
            ctx: ctx,
            rect: resolved.timeLabel.rect,
            text: resolved.timeLabel.text,
            textColor: currentPalette.syncedCrosshairTimeLabelText
        )

        let snapped = candles[resolved.snappedIndex]
        let prevClose: Double? = resolved.snappedIndex > candles.startIndex
            ? candles[resolved.snappedIndex - 1].close
            : self.renderState.previousCloseBeforeVisible
        let content = CrosshairSidebarContent.make(
            candle: snapped,
            previousClose: prevClose,
            cursorPrice: snapped.close,
            snappedX: resolved.verticalLine.from.x,
            mainChartMidX: frames.mainChart.midX,
            cursorReadingOverride: nil,
            chartSkin: renderState.chartSkin,
            copySanitizationMode: self.copySanitizationMode
        )
        drawSidebar(ctx: ctx, content: content, panelFrame: viewport.mainChartFrame)
    }

    /// RFC-C 悬浮信息卡：半透明圆角卡 + 字段行（颜色 up=红/down=绿/flat=白/neutral=黄）。
    /// 停靠：content.dock == .left → 贴 mainChart 左上；.right → 右上。固定不跟手指 Y。
    private func drawSidebar(ctx: CGContext, content: CrosshairSidebarContent, panelFrame: CGRect) {
        let pad: CGFloat = 7, cardW: CGFloat = 126, rowH: CGFloat = 15
        let topRowH: CGFloat = 22
        let rowCount = CGFloat(1 + content.rows.count)   // 日期时间行 + 字段行
        let cardH = topRowH + rowCount * rowH + pad * 2
        let inset: CGFloat = 7
        let x = content.dock == .left ? panelFrame.minX + inset
                                      : panelFrame.maxX - cardW - inset
        let y = panelFrame.minY + inset
        let card = CGRect(x: x, y: y, width: cardW, height: cardH)

        // 背景
        ctx.saveGState()
        let bg = UIBezierPath(roundedRect: card, cornerRadius: 9)
        let palette = currentPalette
        palette.crosshairCardBackground.setFill(); bg.fill()
        palette.crosshairCardBorder.setStroke(); bg.lineWidth = 0.5; bg.stroke()
        ctx.restoreGState()

        func color(_ c: CrosshairSidebarContent.ValueColor) -> UIColor {
            switch c {
            case .up:   return palette.candleUp
            case .down: return palette.candleDown
            case .flat: return palette.crosshairCardFlat
            case .neutral: return palette.crosshairCardNeutral
            }
        }
        func draw(_ s: String, _ rect: CGRect, _ col: UIColor, size: CGFloat = 10,
                  align: NSTextAlignment = .left, weight: UIFont.Weight = .semibold) {
            let para = NSMutableParagraphStyle(); para.alignment = align
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: size, weight: weight),
                .foregroundColor: col, .paragraphStyle: para]
            (s as NSString).draw(in: rect, withAttributes: attrs)
        }

        var cy = card.minY + pad
        let lx = card.minX + 8, rx = card.maxX - 8, innerW = rx - lx
        // 栏顶居中实时价
        draw(content.cursorPriceText, CGRect(x: lx, y: cy, width: innerW, height: topRowH - 4),
             color(content.cursorPriceColor), size: 15, align: .center)
        cy += topRowH
        // 日期(左) · 时间(右)
        draw(content.dateText, CGRect(x: lx, y: cy, width: innerW, height: rowH), color(.neutral))
        if let t = content.timeText {
            draw(t, CGRect(x: lx, y: cy, width: innerW, height: rowH), color(.neutral), align: .right)
        }
        cy += rowH
        // 字段行：标签左、值右
        for row in content.rows {
            draw(row.label, CGRect(x: lx, y: cy, width: innerW, height: rowH),
                 palette.crosshairCardLabel, weight: .regular)
            draw(row.value, CGRect(x: lx, y: cy, width: innerW, height: rowH), color(row.color), align: .right)
            cy += rowH
        }
    }

    /// RFC-B D1：透明文字、无底框（同花顺式）。去掉 background 实心填充，
    /// 加细阴影防糊在 K 线上不可读。10pt 系统字体，居中。轴标 + crosshair 标共用。
    func drawLabelBox(ctx: CGContext, rect: CGRect, text: String, textColor: UIColor? = nil) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 10),
            .foregroundColor: textColor ?? currentPalette.text
        ]
        let str = text as NSString
        let size = str.size(withAttributes: attrs)
        let drawX = rect.midX - size.width / 2
        let drawY = rect.midY - size.height / 2
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setShadow(offset: .zero, blur: 2.5, color: currentPalette.background.cgColor)  // 描边式阴影
        str.draw(at: CGPoint(x: drawX, y: drawY), withAttributes: attrs)
    }
}

#endif
