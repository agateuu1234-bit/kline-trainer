// Kline Trainer Swift Contracts — C3 主图渲染 extension（Wave 1 真实现）
// Spec: kline_trainer_modules_v1.4.md §C3（主图蜡烛 + MA66 + BOLL）
// 几何来自 MainChartLayout（平台无关，host 已测）；本文件仅 UIKit 描边/填充薄层。
// §15.1 #3 编译验证：本文件 3 个方法签名与 KLineView.draw(_:) 派发点逐字匹配。

#if canImport(UIKit)
import UIKit
import CoreGraphics

extension KLineView {
    /// C3 主图蜡烛：按 `renderState.candleGlyphStyle` 分发 12 种形态；
    /// `visualCandles` 仅在平均 K 线模式下替代视觉序列，原始 `renderState.visibleCandles` 保持不变。
    func drawCandles(ctx: CGContext, mapper: CoordinateMapper, candles: ArraySlice<KLineCandle>) {
        let resolvedCandles = renderState.visualCandles ?? candles
        Self.drawCandles(
            ctx: ctx,
            mapper: mapper,
            candles: resolvedCandles,
            palette: currentPalette,
            style: renderState.candleGlyphStyle
        )
    }

    static func drawCandles(
        ctx: CGContext,
        mapper: CoordinateMapper,
        candles: ArraySlice<KLineCandle>,
        palette: UIChartPalette,
        style: CandleGlyphStyle = .default
    ) {
        CandleGlyphUIKitRenderer.draw(
            ctx: ctx,
            mapper: mapper,
            candles: candles,
            palette: palette,
            style: style
        )
    }

    /// C3 MA66：读预计算 candle.ma66 折线（实线），currentPalette.ma66 着色（D1/D4；顺位9 scheme-aware）。
    func drawMA66(ctx: CGContext, mapper: CoordinateMapper, candles: ArraySlice<KLineCandle>) {
        Self.drawMA66(ctx: ctx, mapper: mapper, candles: candles, palette: currentPalette)
    }

    static func drawMA66(ctx: CGContext, mapper: CoordinateMapper, candles: ArraySlice<KLineCandle>, palette: UIChartPalette) {
        let segments = MainChartLayout.ma66Polyline(for: candles, mapper: mapper)
        guard !segments.isEmpty else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        palette.ma66.setStroke()
        ctx.setLineWidth(3 / mapper.displayScale)
        ctx.setLineJoin(.round)
        // 单点段无法成线，跳过（D9：polylineSegments 在 nil 处断段，孤立单点是边角产物）。
        for segment in segments where segment.count >= 2 {
            ctx.move(to: segment[0])
            for point in segment.dropFirst() { ctx.addLine(to: point) }
            ctx.strokePath()
        }
    }

    /// C3 BOLL：上/中/下三轨虚线（D3 plan v1.5 L6），无填充（D2），currentPalette.bollLine 着色（D4；顺位9 scheme-aware）。
    func drawBOLL(ctx: CGContext, mapper: CoordinateMapper, candles: ArraySlice<KLineCandle>) {
        Self.drawBOLL(ctx: ctx, mapper: mapper, candles: candles, palette: currentPalette)
    }

    static func drawBOLL(ctx: CGContext, mapper: CoordinateMapper, candles: ArraySlice<KLineCandle>, palette: UIChartPalette) {
        let boll = MainChartLayout.bollPolylines(for: candles, mapper: mapper)
        let lines = [boll.upper, boll.mid, boll.lower]
        guard lines.contains(where: { !$0.isEmpty }) else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        palette.bollLine.setStroke()
        ctx.setLineWidth(2.2 / mapper.displayScale)
        // D3：BOLL 虚线。dash 段长由 host 已测的 MainChartLayout.dashPattern 提供（H1 修订）。
        // saveGState/restoreGState（上方 defer）配对保证 dash 不泄漏给后续 drawVolume/drawMACD——
        // 此配对正确性靠 defer 紧跟 saveGState 的惯用法 + code review，无运行期自动验证（H1 如实记录）。
        ctx.setLineDash(phase: 0, lengths: MainChartLayout.dashPattern(displayScale: mapper.displayScale))
        for line in lines {
            // 单点段无法成线，跳过（D9，同 drawMA66）。
            for segment in line where segment.count >= 2 {
                ctx.move(to: segment[0])
                for point in segment.dropFirst() { ctx.addLine(to: point) }
                ctx.strokePath()
            }
        }
    }

    /// 轨道 B2 / B2.5：主图动态叠加折线（点坐标直传线宽 + 虚线）与 SAR 离散转向点渲染。
    static func drawMainOverlays(
        ctx: CGContext,
        overlayData: MainChartOverlayData,
        scheme: AppColorScheme,
        skin: AppChartSkin = .default,
        scale: CGFloat,
        clipRect: CGRect? = nil
    ) {
        _ = scale
        let allLines = overlayData.maPolylines
            + overlayData.emaPolylines
            + overlayData.bollPolylines
            + overlayData.extraPolylines
        guard !allLines.isEmpty || !overlayData.scatterGroups.isEmpty else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        if let clipRect, clipRect.width > 0, clipRect.height > 0 {
            ctx.clip(to: clipRect)
        }
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        for polyline in allLines {
            let rgba = polyline.resolvedColor(for: scheme, skin: skin)
            let color = IndicatorColorPalette.uiColor(rgba).cgColor
            let width = (polyline.lineWidthPt.isFinite && polyline.lineWidthPt > 0) ? polyline.lineWidthPt : 1.5
            let dash = polyline.dashPattern ?? []
            for segment in polyline.segments where !segment.isEmpty {
                if segment.count == 1 {
                    let pt = segment[0]
                    guard pt.x.isFinite, pt.y.isFinite else { continue }
                    let radius = max(width, 2.0)
                    ctx.setLineDash(phase: 0, lengths: [])
                    ctx.setFillColor(color)
                    ctx.fillEllipse(in: CGRect(
                        x: pt.x - radius,
                        y: pt.y - radius,
                        width: radius * 2,
                        height: radius * 2
                    ))
                } else {
                    ctx.setLineDash(phase: 0, lengths: dash)
                    ctx.setStrokeColor(color)
                    ctx.setLineWidth(width)
                    ctx.move(to: segment[0])
                    for point in segment.dropFirst() { ctx.addLine(to: point) }
                    ctx.strokePath()
                }
            }
        }
        ctx.setLineDash(phase: 0, lengths: [])
        drawScatterGroups(ctx: ctx, groups: overlayData.scatterGroups, scheme: scheme, skin: skin)
    }

    private static func drawScatterGroups(
        ctx: CGContext,
        groups: [MainOverlayScatterGroup],
        scheme: AppColorScheme,
        skin: AppChartSkin
    ) {
        var resolvedByRole: [IndicatorColorRole: CGColor] = [:]
        for group in groups where group.radiusPt.isFinite && group.radiusPt > 0 {
            let radius = group.radiusPt
            let diameter = radius * 2
            for point in group.points where point.center.x.isFinite && point.center.y.isFinite {
                let fg: CGColor
                if let cached = resolvedByRole[point.colorRole] {
                    fg = cached
                } else {
                    let rgba = point.resolvedColor(for: scheme, skin: skin)
                    fg = IndicatorColorPalette.uiColor(rgba).cgColor
                    resolvedByRole[point.colorRole] = fg
                }
                ctx.setFillColor(fg)
                let rect = CGRect(
                    x: point.center.x - radius,
                    y: point.center.y - radius,
                    width: diameter,
                    height: diameter
                )
                ctx.fillEllipse(in: rect)
            }
        }
    }
}

#endif
