// Kline Trainer Swift Contracts — K 线 12 种形态纯几何流式布局（平台无关）
// 本文件不 import UIKit：所有几何均在 host `swift test` 直接断言。
// 提供零堆分配的 `forEach*` 流式遍历接口供 120Hz UIKit 渲染层直接消费，
// 几何结构定义与数组汇总接口位于 `CandleGlyphGeometryTypes.swift`。

import CoreGraphics
import Foundation

// MARK: - 12 种形态流式几何生成器

public enum CandleGlyphLayout {
    // MARK: - 流式遍历接口（120Hz 渲染零中间数组分配）

    public static func forEachClassicGlyph(
        for candles: ArraySlice<KLineCandle>,
        mapper: CoordinateMapper,
        style: CandleGlyphStyle,
        _ body: (ClassicCandleGlyph) -> Void
    ) {
        guard hasValidGeometry(candles: candles, mapper: mapper) else { return }
        let width = safeCandleWidth(mapper: mapper)
        let showsWick = style != .bodyOnlyNoWick
        let wantsHollowAll = style == .allHollow
        let wantsHollowUp = style == .hollowUpSolidDown

        for index in candles.indices {
            let c = candles[index]
            let isHollowBase = wantsHollowAll || (wantsHollowUp && c.close >= c.open)
            let isHollow = isHollowBase && width >= 2.0
            if showsWick {
                guard let m = mapFullCandle(c, index: index, mapper: mapper) else { continue }
                let rect = makeBodyRect(
                    cx: m.cx, width: width, yOpen: m.yOpen, yClose: m.yClose, minHeight: MainChartLayout.minDojiBodyHeightPt
                )
                let wicks = makeClassicWicks(
                    cx: m.cx, yHigh: m.yHigh, yLow: m.yLow, bodyRect: rect, showsWick: true, isHollow: isHollow
                )
                body(ClassicCandleGlyph(
                    bodyRect: rect,
                    fullWick: wicks.full,
                    upperWick: wicks.upper,
                    lowerWick: wicks.lower,
                    isUp: m.isUp,
                    isHollow: isHollow,
                    showsWick: true
                ))
            } else {
                guard let m = mapBodyCandle(c, index: index, mapper: mapper) else { continue }
                let rect = makeBodyRect(
                    cx: m.cx, width: width, yOpen: m.yOpen, yClose: m.yClose, minHeight: MainChartLayout.minDojiBodyHeightPt
                )
                body(ClassicCandleGlyph(
                    bodyRect: rect,
                    fullWick: nil,
                    upperWick: nil,
                    lowerWick: nil,
                    isUp: m.isUp,
                    isHollow: isHollow,
                    showsWick: false
                ))
            }
        }
    }

    public static func forEachOHLCBarGlyph(
        for candles: ArraySlice<KLineCandle>,
        mapper: CoordinateMapper,
        _ body: (OHLCBarGlyph) -> Void
    ) {
        guard hasValidGeometry(candles: candles, mapper: mapper) else { return }
        let step = mapper.viewport.geometry.candleStep
        let width = safeCandleWidth(mapper: mapper)
        let tickHalf = max(0.5, min(width * 0.5, step * 0.45))
        let lineWidth = max(1.0, min(1.5, width * 0.28))

        for index in candles.indices {
            guard let m = mapFullCandle(candles[index], index: index, mapper: mapper) else { continue }
            let yTop = min(m.yHigh, m.yLow)
            let yBottom = max(max(m.yHigh, m.yLow), yTop + 1.0)
            body(OHLCBarGlyph(
                spine: CandleLineSegment(start: CGPoint(x: m.cx, y: yTop), end: CGPoint(x: m.cx, y: yBottom)),
                openTick: CandleLineSegment(start: CGPoint(x: m.cx - tickHalf, y: m.yOpen), end: CGPoint(x: m.cx, y: m.yOpen)),
                closeTick: CandleLineSegment(start: CGPoint(x: m.cx, y: m.yClose), end: CGPoint(x: m.cx + tickHalf, y: m.yClose)),
                lineWidth: lineWidth,
                isUp: m.isUp
            ))
        }
    }

    public static func forEachWaterfallBlockGlyph(
        for candles: ArraySlice<KLineCandle>,
        mapper: CoordinateMapper,
        _ body: (WaterfallBlockGlyph) -> Void
    ) {
        guard hasValidGeometry(candles: candles, mapper: mapper) else { return }
        for index in candles.indices {
            guard let m = mapBodyCandle(candles[index], index: index, mapper: mapper) else { continue }
            let slot = slotBounds(index: index, mapper: mapper)
            let rect = makeCenteredRect(
                minX: slot.minX,
                width: slot.width,
                yOpen: m.yOpen,
                yClose: m.yClose,
                minHeight: 2.0
            )
            body(WaterfallBlockGlyph(rect: rect, isUp: m.isUp))
        }
    }

    public static func forEachCapsuleGlyph(
        for candles: ArraySlice<KLineCandle>,
        mapper: CoordinateMapper,
        _ body: (CapsuleGlyph) -> Void
    ) {
        guard hasValidGeometry(candles: candles, mapper: mapper) else { return }
        let step = mapper.viewport.geometry.candleStep
        let width = safeCandleWidth(mapper: mapper)
        let pillWidth = min(step * 0.92, max(1.0, width * 0.92))
        let radius = pillWidth * 0.5

        for index in candles.indices {
            guard let m = mapFullCandle(candles[index], index: index, mapper: mapper) else { continue }
            let outerRect = makeCenteredRect(
                minX: m.cx - radius,
                width: pillWidth,
                yOpen: m.yHigh,
                yClose: m.yLow,
                minHeight: pillWidth
            )
            let rawInner = makeCenteredRect(
                minX: m.cx - radius,
                width: pillWidth,
                yOpen: m.yOpen,
                yClose: m.yClose,
                minHeight: pillWidth
            )
            let clampedMinY = min(max(rawInner.minY, outerRect.minY), max(outerRect.minY, outerRect.maxY - rawInner.height))
            let clampedHeight = min(rawInner.height, outerRect.height)
            let innerRect = CGRect(x: rawInner.minX, y: clampedMinY, width: pillWidth, height: clampedHeight)
            body(CapsuleGlyph(outerRect: outerRect, innerRect: innerRect, cornerRadius: radius, isUp: m.isUp))
        }
    }

    public static func forEachDumbbellGlyph(
        for candles: ArraySlice<KLineCandle>,
        mapper: CoordinateMapper,
        _ body: (DumbbellGlyph) -> Void
    ) {
        guard hasValidGeometry(candles: candles, mapper: mapper) else { return }
        let step = mapper.viewport.geometry.candleStep
        let width = safeCandleWidth(mapper: mapper)
        let closeRadius = min(step * 0.42, max(1.2, min(4.2, width * 0.44)))
        let openRadius = min(closeRadius * 0.6, max(0.8, min(1.8, width * 0.22)))
        let stemLineWidth = min(max(1.0, width * 0.25), 1.8)

        for index in candles.indices {
            guard let m = mapFullCandle(candles[index], index: index, mapper: mapper) else { continue }
            body(DumbbellGlyph(
                spine: CandleLineSegment(start: CGPoint(x: m.cx, y: m.yHigh), end: CGPoint(x: m.cx, y: m.yLow)),
                stem: CandleLineSegment(start: CGPoint(x: m.cx, y: m.yOpen), end: CGPoint(x: m.cx, y: m.yClose)),
                stemLineWidth: stemLineWidth,
                openCenter: CGPoint(x: m.cx, y: m.yOpen),
                openRadius: openRadius,
                closeCenter: CGPoint(x: m.cx, y: m.yClose),
                closeRadius: closeRadius,
                isUp: m.isUp
            ))
        }
    }

    public static func forEachEllipseBubbleGlyph(
        for candles: ArraySlice<KLineCandle>,
        mapper: CoordinateMapper,
        _ body: (EllipseBubbleGlyph) -> Void
    ) {
        guard hasValidGeometry(candles: candles, mapper: mapper) else { return }
        let step = mapper.viewport.geometry.candleStep
        let width = safeCandleWidth(mapper: mapper)
        let maxVolume = candles.reduce(Double(0)) { current, c in
            guard c.open.isFinite, c.high.isFinite, c.low.isFinite, c.close.isFinite else { return current }
            return max(current, max(0.0, Double(c.volume)))
        }
        let maxRx = max(0.5, step * 0.46)
        let baseRx = min(maxRx, max(0.5, width * 0.52))
        let minRx = min(1.0, maxRx * 0.55)

        for index in candles.indices {
            guard let m = mapBodyCandle(candles[index], index: index, mapper: mapper) else { continue }
            let volRatio: CGFloat = maxVolume > 0
                ? CGFloat(0.55 + (max(0.0, Double(m.volume)) / maxVolume) * 0.65)
                : 0.85
            let rx = min(maxRx, max(minRx, baseRx * volRatio))
            let ry = max(2.0, abs(m.yClose - m.yOpen) * 0.5)
            let cy = (m.yOpen + m.yClose) * 0.5
            let rect = CGRect(x: m.cx - rx, y: cy - ry, width: rx * 2, height: ry * 2)
            body(EllipseBubbleGlyph(rect: rect, isUp: m.isUp))
        }
    }

    public static func forEachCylinderGlyph(
        for candles: ArraySlice<KLineCandle>,
        mapper: CoordinateMapper,
        _ body: (CylinderGlyph) -> Void
    ) {
        guard hasValidGeometry(candles: candles, mapper: mapper) else { return }
        let step = mapper.viewport.geometry.candleStep
        let width = safeCandleWidth(mapper: mapper)
        let columnWidth = min(step * 0.90, max(1.5, width * 0.92))

        for index in candles.indices {
            guard let m = mapBodyCandle(candles[index], index: index, mapper: mapper) else { continue }
            let rect = makeCenteredRect(
                minX: m.cx - columnWidth * 0.5,
                width: columnWidth,
                yOpen: m.yOpen,
                yClose: m.yClose,
                minHeight: 3.0
            )
            let corner = min(columnWidth * 0.35, rect.height * 0.5)
            body(CylinderGlyph(rect: rect, cornerRadius: corner, isUp: m.isUp))
        }
    }

    public static func forEachStepRibbonItem(
        for candles: ArraySlice<KLineCandle>,
        mapper: CoordinateMapper,
        _ body: (StepRibbonItem) -> Void
    ) {
        guard hasValidGeometry(candles: candles, mapper: mapper) else { return }
        var needsBreak = true
        for index in candles.indices {
            guard let m = mapBodyCandle(candles[index], index: index, mapper: mapper) else {
                needsBreak = true
                continue
            }
            let slot = slotBounds(index: index, mapper: mapper)
            let rect = makeCenteredRect(
                minX: slot.minX,
                width: slot.width,
                yOpen: m.yOpen,
                yClose: m.yClose,
                minHeight: 2.0
            )
            body(StepRibbonItem(
                block: WaterfallBlockGlyph(rect: rect, isUp: m.isUp),
                stepStart: CGPoint(x: slot.minX, y: m.yClose),
                stepEnd: CGPoint(x: slot.maxX, y: m.yClose),
                startsNewRun: needsBreak
            ))
            needsBreak = false
        }
    }
}

// MARK: - 内部几何辅助

private extension CandleGlyphLayout {
    struct MappedFullCandle {
        let cx: CGFloat
        let yOpen: CGFloat
        let yHigh: CGFloat
        let yLow: CGFloat
        let yClose: CGFloat
        let isUp: Bool
    }

    struct MappedBodyCandle {
        let cx: CGFloat
        let yOpen: CGFloat
        let yClose: CGFloat
        let isUp: Bool
        let volume: Int64
    }

    static func hasValidGeometry(candles: ArraySlice<KLineCandle>, mapper: CoordinateMapper) -> Bool {
        guard !candles.isEmpty else { return false }
        let step = mapper.viewport.geometry.candleStep
        let span = mapper.viewport.priceRange.max - mapper.viewport.priceRange.min
        return step.isFinite && step > 0
            && span.isFinite && span > 0
            && mapper.viewport.mainChartFrame.height.isFinite
            && mapper.viewport.mainChartFrame.height > 0
    }

    private static func safeCandleWidth(mapper: CoordinateMapper) -> CGFloat {
        let w = mapper.viewport.geometry.candleWidth
        if w.isFinite, w > 0 { return w }
        return max(1.0, mapper.viewport.geometry.candleStep * 0.7)
    }

    private static func safeDisplayScale(_ mapper: CoordinateMapper) -> CGFloat {
        let s = mapper.displayScale
        return (s.isFinite && s > 0) ? s : 2.0
    }

    private static func snap(_ value: CGFloat, scale: CGFloat) -> CGFloat {
        (value * scale).rounded(.toNearestOrAwayFromZero) / scale
    }

    private static func slotBounds(index: Int, mapper: CoordinateMapper) -> (minX: CGFloat, maxX: CGFloat, width: CGFloat) {
        let vp = mapper.viewport
        let step = vp.geometry.candleStep
        let scale = safeDisplayScale(mapper)
        let rel = CGFloat(index - vp.startIndex)
        let x0 = snap((rel - 0.5) * step + vp.pixelShift, scale: scale)
        let x1 = snap((rel + 0.5) * step + vp.pixelShift, scale: scale)
        let minPixel = 1.0 / scale
        return (x0, max(x0 + minPixel, x1), max(minPixel, x1 - x0))
    }

    private static func mapFullCandle(_ c: KLineCandle, index: Int, mapper: CoordinateMapper) -> MappedFullCandle? {
        guard c.open.isFinite, c.high.isFinite, c.low.isFinite, c.close.isFinite else { return nil }
        let cx = mapper.indexToX(index)
        let yOpen = mapper.priceToY(c.open)
        let yHigh = mapper.priceToY(c.high)
        let yLow = mapper.priceToY(c.low)
        let yClose = mapper.priceToY(c.close)
        guard cx.isFinite, yOpen.isFinite, yHigh.isFinite, yLow.isFinite, yClose.isFinite else { return nil }
        return MappedFullCandle(cx: cx, yOpen: yOpen, yHigh: yHigh, yLow: yLow, yClose: yClose, isUp: c.close >= c.open)
    }

    private static func mapBodyCandle(_ c: KLineCandle, index: Int, mapper: CoordinateMapper) -> MappedBodyCandle? {
        guard c.open.isFinite, c.high.isFinite, c.low.isFinite, c.close.isFinite else { return nil }
        let cx = mapper.indexToX(index)
        let yOpen = mapper.priceToY(c.open)
        let yClose = mapper.priceToY(c.close)
        guard cx.isFinite, yOpen.isFinite, yClose.isFinite else { return nil }
        return MappedBodyCandle(cx: cx, yOpen: yOpen, yClose: yClose, isUp: c.close >= c.open, volume: c.volume)
    }

    private static func makeBodyRect(
        cx: CGFloat,
        width: CGFloat,
        yOpen: CGFloat,
        yClose: CGFloat,
        minHeight: CGFloat
    ) -> CGRect {
        let top = min(yOpen, yClose)
        let bottom = max(yOpen, yClose)
        let height = max(bottom - top, minHeight)
        return CGRect(x: cx - width * 0.5, y: top, width: width, height: height)
    }

    private static func makeCenteredRect(
        minX: CGFloat,
        width: CGFloat,
        yOpen: CGFloat,
        yClose: CGFloat,
        minHeight: CGFloat
    ) -> CGRect {
        let rawSpan = abs(yClose - yOpen)
        let height = max(rawSpan, minHeight)
        let top = rawSpan >= minHeight ? min(yOpen, yClose) : ((yOpen + yClose) * 0.5 - height * 0.5)
        return CGRect(x: minX, y: top, width: width, height: height)
    }

    private static func makeClassicWicks(
        cx: CGFloat,
        yHigh: CGFloat,
        yLow: CGFloat,
        bodyRect: CGRect,
        showsWick: Bool,
        isHollow: Bool
    ) -> (full: CandleLineSegment?, upper: CandleLineSegment?, lower: CandleLineSegment?) {
        guard showsWick else { return (nil, nil, nil) }
        if !isHollow {
            return (CandleLineSegment(start: CGPoint(x: cx, y: yHigh), end: CGPoint(x: cx, y: yLow)), nil, nil)
        }
        let upper: CandleLineSegment? = yHigh < bodyRect.minY
            ? CandleLineSegment(start: CGPoint(x: cx, y: yHigh), end: CGPoint(x: cx, y: bodyRect.minY))
            : nil
        let lower: CandleLineSegment? = yLow > bodyRect.maxY
            ? CandleLineSegment(start: CGPoint(x: cx, y: bodyRect.maxY), end: CGPoint(x: cx, y: yLow))
            : nil
        return (nil, upper, lower)
    }
}
