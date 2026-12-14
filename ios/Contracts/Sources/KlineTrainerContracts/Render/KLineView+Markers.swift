// Kline Trainer Swift Contracts — C5 交易标记渲染（UIKit 薄层）
// Spec: kline_trainer_modules_v1.4.md §C5 L1298-1313 + plan v1.5 §4.3 L753-771
//
// 几何/锚位/字母字符在 MarkersLayout.swift（平台无关）；本文件只做 UIKit 圆点 + 字母。

#if canImport(UIKit)
import UIKit
import CoreGraphics

extension KLineView {
    /// C5 交易标记：遍历 markers，二分定位候选 K 线（D9 越界跳过），
    /// dot center 锚到收盘价 Y（D10），buy = currentPalette.candleUp + "B"，sell = currentPalette.candleDown + "S"（顺位9 scheme-aware）。
    func drawMarkers(ctx: CGContext,
                     viewport: ChartViewport,
                     mapper: CoordinateMapper,
                     markers: [TradeMarker],
                     resolvedMarkers: [ResolvedMarker]? = nil,
                     candles: ArraySlice<KLineCandle>) {
        guard !candles.isEmpty else { return }
        let placements: [MarkerPlacement]
        if let resolved = resolvedMarkers {
            placements = MarkersLayout.resolvedPlacements(
                mapper: mapper, resolvedMarkers: resolved, candles: candles)
        } else {
            guard !markers.isEmpty else { return }
            placements = MarkersLayout.markerPlacements(
                mapper: mapper, markers: markers, candles: candles)
        }
        guard !placements.isEmpty else { return }

        ctx.saveGState()
        defer { ctx.restoreGState() }

        // D10：dot 半径 5pt，字母 10pt bold 居中。
        // 顺位9/codex R3-F1：字母为饱和涨/跌圆点上的覆盖小文字（10pt，须 ≥4.5:1）。按 fill 选高对比色——
        // buy 红点 → 白字（两 scheme 4.71/5.42:1）；sell 绿点 → 黑字（两 scheme 7.0/4.86:1）。
        // 方向固定（红点偏暗→白胜、绿点偏亮→黑胜，两 scheme 一致），无需运行时算亮度。点底色仍 scheme-aware。
        let radius: CGFloat = 5
        let font = UIFont.boldSystemFont(ofSize: 10)

        for p in placements {
            let color: UIColor
            let letter: String
            let glyphColor: UIColor
            let strokeColor: UIColor?
            switch p.direction {
            case .buy:
                color = currentPalette.buyMarkerFill
                letter = "B"
                glyphColor = currentPalette.buyMarkerText
                strokeColor = currentPalette.buyMarkerStroke
            case .sell:
                color = currentPalette.sellMarkerFill
                letter = "S"
                glyphColor = currentPalette.sellMarkerText
                strokeColor = currentPalette.sellMarkerStroke
            }
            color.setFill()
            let dotRect = CGRect(x: p.center.x - radius, y: p.center.y - radius,
                                 width: radius * 2, height: radius * 2)
            ctx.fillEllipse(in: dotRect)
            if let strokeColor {
                ctx.setStrokeColor(strokeColor.cgColor)
                ctx.setLineWidth(1.0)
                ctx.strokeEllipse(in: dotRect.insetBy(dx: 0.5, dy: 0.5))
            }

            let textAttrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: glyphColor]
            let str = letter as NSString
            let size = str.size(withAttributes: textAttrs)
            let drawX = p.center.x - size.width / 2
            let drawY = p.center.y - size.height / 2
            str.draw(at: CGPoint(x: drawX, y: drawY), withAttributes: textAttrs)
        }
    }
}

#endif
