// Kline Trainer Swift Contracts — C5 十字光标布局纯函数（平台无关）
// Spec: kline_trainer_modules_v1.4.md §C5 L1298-1313 + plan 2026-05-26-pr-c5-crosshair-markers.md
//
// 本文件不 import UIKit：所有几何/文本字符串在 host swift test 真断言。
// drawXxx 的 UIKit 描边/填充/文本绘制薄层在 KLineView+Crosshair.swift（#if canImport(UIKit)）。
//
// 顺位5：竖线吸附最近蜡烛中心（snappedCandleIndex），横线/价签自由 Y，时签随吸附蜡烛（spec D1/D2/D4）。
// 吸附在本纯层 draw-time，用 resolve 入参的 post-pinch viewport mapper（spec D5）。
// resolve 守卫：point==nil / point 落 mainChartFrame 外（半开区间）/ candles.isEmpty → nil（spec D3）。

import Foundation
import CoreGraphics

/// 十字光标一对横竖线段（竖线端点 = 整 panel（frames 非 nil）或 mainChartFrame）。
struct CrosshairLines: Equatable, Sendable {
    let horizontal: LineSegment
    let vertical: LineSegment

    struct LineSegment: Equatable, Sendable {
        let from: CGPoint
        let to: CGPoint
    }
}

enum CrosshairHoverZone: Equatable, Sendable {
    case mainChart
    case subChart(
        slotIndex: Int,
        type: SubChartIndicatorType,
        plotFrame: CGRect,
        valueRange: NonDegenerateRange
    )
}

/// resolve 聚合结果：竖线吸附 + 横线/价签自由 Y + 时签吸附 X，单一 snappedIndex 真相。
struct CrosshairResolved: Equatable, Sendable {
    let lines: CrosshairLines
    let priceLabel: Label
    let timeLabel: Label
    let snappedIndex: Int
    let hoverZone: CrosshairHoverZone
    let cursorReadingText: String

    struct Label: Equatable, Sendable {
        let rect: CGRect
        let text: String
    }
}

/// WP-A4：联动屏几何解析结果（贯穿主副图的同步竖线 + 底部时间签 + 可选大→小区间高亮带）。
struct SyncedCrosshairResolved: Equatable, Sendable {
    let verticalLine: CrosshairLines.LineSegment
    let timeLabel: CrosshairResolved.Label
    let snappedIndex: Int
    let highlightBandRect: CGRect?
}

enum CrosshairLayout {
    /// B2.6 §1.1: 十字光标线宽与透明度（在 3x 屏下比 0.33pt 清晰，同时以 0.85 alpha 保持从属层级）。
    static let lineWidthPt: CGFloat = 0.75
    static let lineAlpha: CGFloat = 0.85

    // per-frame 分配修复：不可变缓存 formatter（固定 tz/locale/format，建后永不变异 → 并发只读安全，spec §3.1）。
    // DateFormatter 在项目工具链(Xcode16)已 Sendable → 纯 static let 即可（编译器全检、零 suppression；加 nonisolated(unsafe) 反触发 "unnecessary" 告警）。
    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.timeZone = TrainingSetPeriodSemantics.shanghaiTimeZone
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()

    /// 吸附蜡烛 datetime → 时间标签串（internal 供并发压测直调）。
    static func formatTimeLabel(_ datetime: Int64) -> String {
        timeFormatter.string(from: Date(timeIntervalSince1970: TimeInterval(datetime)))
    }

    /// 吸附核心（spec D2/D3）：返回离 `x` 最近蜡烛中心的索引，clamp 到 `candles` 切片自身界限。
    /// 算法：seed = round((x − pixelShift)/candleStep) + startIndex；两侧 {seed−1,seed,seed+1}
    /// 取 |indexToX − x| 最小（严格 <，tie 保留较小 index）；再 clamp [candles.startIndex, candles.endIndex−1]。
    /// 调用方须先保证 !candles.isEmpty（resolve 已守）；indexToX 对任意 Int 线性有定义，越界邻居照常参与比较。
    static func snappedCandleIndex(at x: CGFloat, mapper: CoordinateMapper,
                                   candles: ArraySlice<KLineCandle>) -> Int {
        let vp = mapper.viewport
        let seed = vp.startIndex
            + Int(((x - vp.pixelShift) / vp.geometry.candleStep).rounded(.toNearestOrAwayFromZero))
        // 两侧校正：从较小者起遍历，严格 < ⇒ 距离相等时保留较小 index（确定性 tie-break）。
        var best = seed - 1
        var bestDist = abs(mapper.indexToX(seed - 1) - x)
        for cand in [seed, seed + 1] {
            let d = abs(mapper.indexToX(cand) - x)
            if d < bestDist { best = cand; bestDist = d }
        }
        // clamp 到切片自身有效索引（slice-safe total；生产下 == viewport 窗口）。
        return min(max(best, candles.startIndex), candles.endIndex - 1)
    }

    /// B2.6 §1.3: 判断触点是否落在十字光标可交互范围（主图安全带以下至底部可见副图）。
    static func containsInteractivePoint(
        _ point: CGPoint,
        mainPlotFrame: CGRect,
        frames: ChartPanelFrames?,
        subCharts: [SubChartRenderData]
    ) -> Bool {
        guard mainPlotFrame.width > 0, mainPlotFrame.height > 0,
              point.x >= mainPlotFrame.minX, point.x < mainPlotFrame.maxX else {
            return false
        }
        if subCharts.isEmpty {
            return point.y >= mainPlotFrame.minY && point.y < mainPlotFrame.maxY
        }
        let bottomY = frames?.contentBottomY ?? (subCharts.last?.frame.maxY ?? mainPlotFrame.maxY)
        return point.y >= mainPlotFrame.minY && point.y < bottomY
    }

    /// WP-A4：旋转或窗口尺寸收缩后，将原位置已越界的黏滞主控十字光标安全钳制到当前可交互区域内。
    static func clampedInteractivePoint(
        _ point: CGPoint,
        mainPlotFrame: CGRect,
        frames: ChartPanelFrames?,
        subCharts: [SubChartRenderData]
    ) -> CGPoint? {
        guard mainPlotFrame.width > 0, mainPlotFrame.height > 0,
              point.x.isFinite, point.y.isFinite else {
            return nil
        }
        let bottomY = subCharts.isEmpty
            ? mainPlotFrame.maxY
            : (frames?.contentBottomY ?? (subCharts.last?.frame.maxY ?? mainPlotFrame.maxY))
        guard bottomY > mainPlotFrame.minY else { return nil }
        let maxX = max(mainPlotFrame.minX, mainPlotFrame.maxX - 0.5)
        let maxY = max(mainPlotFrame.minY, bottomY - 0.5)
        return CGPoint(
            x: min(max(point.x, mainPlotFrame.minX), maxX),
            y: min(max(point.y, mainPlotFrame.minY), maxY)
        )
    }

    static func formatSubChartValue(_ value: Double, type: SubChartIndicatorType) -> String {
        guard value.isFinite else { return "--" }
        switch type {
        case .vol, .obv:
            let base = abs(value) < 0.5 ? 0.0 : value
            let normalized = (type == .vol) ? max(0.0, base) : base
            let mag = abs(normalized)
            if mag >= 1e8 {
                let scaled = (normalized / 1e8 * 100.0).rounded() / 100.0
                return String(format: "%.2f亿", scaled == 0 ? 0.0 : scaled)
            }
            if mag >= 1e4 {
                let scaled = (normalized / 1e4 * 10.0).rounded() / 10.0
                return String(format: "%.1f万", scaled == 0 ? 0.0 : scaled)
            }
            return String(format: "%.0f", normalized == 0 ? 0.0 : normalized)
        case .kdj, .rsi, .wr, .cci, .dmi, .vr, .mfi, .psy, .arbr, .cr, .stochRSI:
            let rounded = (value * 10.0).rounded() / 10.0
            return String(format: "%.1f", rounded == 0 ? 0.0 : rounded)
        case .none, .macd, .atr, .bias, .dma, .trix, .mtm, .roc, .cmf, .emv:
            let rounded = (value * 100.0).rounded() / 100.0
            return String(format: "%.2f", rounded == 0 ? 0.0 : rounded)
        }
    }

    private static func resolveZone(
        atY y: CGFloat,
        mainPlotFrame: CGRect,
        subCharts: [SubChartRenderData]
    ) -> (zone: CrosshairHoverZone, clampedY: CGFloat) {
        if subCharts.isEmpty {
            return (.mainChart, y)
        }
        var candidates: [(zone: CrosshairHoverZone, minY: CGFloat, maxY: CGFloat)] = [
            (.mainChart, mainPlotFrame.minY, mainPlotFrame.maxY)
        ]
        for sub in subCharts where sub.plotFrame.height > 0 {
            candidates.append((
                .subChart(slotIndex: sub.slotIndex, type: sub.type, plotFrame: sub.plotFrame, valueRange: sub.valueRange),
                sub.plotFrame.minY,
                sub.plotFrame.maxY
            ))
        }
        for c in candidates where y >= c.minY && y < c.maxY {
            return (c.zone, y)
        }
        // 缝隙 / 副图图例带内：安全吸附到最近的合法绘图区，不闪烁、不消失。
        var best = candidates[0]
        var bestDist = CGFloat.greatestFiniteMagnitude
        for c in candidates {
            let upper = max(c.minY, c.maxY - 0.5)
            let dist: CGFloat
            if y < c.minY {
                dist = c.minY - y
            } else if y > upper {
                dist = y - upper
            } else {
                dist = 0
            }
            if dist < bestDist {
                bestDist = dist
                best = c
            }
        }
        let upper = max(best.minY, best.maxY - 0.5)
        return (best.zone, min(max(y, best.minY), upper))
    }

    /// 单一入口（spec D6 + RFC-C + B2.6 全区扩展）。
    /// frames 非 nil → 竖线贯穿整 panel（mainChart.minY..contentBottomY）；传 `subCharts` 时支持滑入任意可见副图并实时显示副图纵坐标数值。
    static func resolve(at point: CGPoint?, mapper: CoordinateMapper,
                        candles: ArraySlice<KLineCandle>,
                        frames: ChartPanelFrames? = nil,
                        subCharts: [SubChartRenderData] = []) -> CrosshairResolved? {
        guard let point else { return nil }
        let frame = mapper.viewport.mainChartFrame
        guard containsInteractivePoint(point, mainPlotFrame: frame, frames: frames, subCharts: subCharts) else {
            return nil
        }
        guard !candles.isEmpty else { return nil }          // D3 空切片守卫

        let snappedIndex = snappedCandleIndex(at: point.x, mapper: mapper, candles: candles)
        let snappedX = mapper.indexToX(snappedIndex)
        let resolvedZone = resolveZone(atY: point.y, mainPlotFrame: frame, subCharts: subCharts)
        let horizontalY = resolvedZone.clampedY

        // 竖线纵向延展：frames 非 nil → 贯穿 mainChart.minY..contentBottomY；nil → 限 mainChartFrame（旧行为）。
        let verticalTop = frames?.mainChart.minY ?? frame.minY
        let verticalBottom = frames?.contentBottomY ?? (subCharts.last?.frame.maxY ?? frame.maxY)

        let lines = CrosshairLines(
            horizontal: .init(from: CGPoint(x: frame.minX, y: horizontalY),
                              to: CGPoint(x: frame.maxX, y: horizontalY)),
            vertical: .init(from: CGPoint(x: snappedX, y: verticalTop),
                            to: CGPoint(x: snappedX, y: verticalBottom)))

        // 左侧实时读数标签：主图显股价，副图由 IndicatorMapper.yToValue 反算并按指标类型格式化。
        let cursorReadingText: String
        switch resolvedZone.zone {
        case .mainChart:
            cursorReadingText = String(format: "%.2f", mapper.yToPrice(horizontalY))
        case .subChart(_, let subType, let subPlotFrame, let subRange):
            let indMapper = IndicatorMapper(
                frame: subPlotFrame,
                valueRange: subRange,
                geometry: mapper.viewport.geometry,
                viewport: mapper.viewport,
                displayScale: mapper.displayScale
            )
            cursorReadingText = formatSubChartValue(indMapper.yToValue(horizontalY), type: subType)
        }

        let priceWidth: CGFloat = 60, priceHeight: CGFloat = 18
        let priceRect = CGRect(x: frame.minX, y: horizontalY - priceHeight / 2,
                               width: priceWidth, height: priceHeight)
        let priceLabel = CrosshairResolved.Label(rect: priceRect, text: cursorReadingText)

        // 时签：吸附蜡烛 datetime（UTC+8 / en_US_POSIX，D4）；水平居中 snappedX，底贴 contentBottomY。
        let datetime = candles[snappedIndex].datetime
        let timeBottom = frames?.contentBottomY ?? (subCharts.last?.frame.maxY ?? frame.maxY)
        let timeWidth: CGFloat = 120, timeHeight: CGFloat = 18
        let timeRect = CGRect(x: snappedX - timeWidth / 2, y: timeBottom - timeHeight,
                              width: timeWidth, height: timeHeight)
        let timeLabel = CrosshairResolved.Label(rect: timeRect, text: Self.formatTimeLabel(datetime))

        return CrosshairResolved(
            lines: lines,
            priceLabel: priceLabel,
            timeLabel: timeLabel,
            snappedIndex: snappedIndex,
            hoverZone: resolvedZone.zone,
            cursorReadingText: cursorReadingText
        )
    }

    /// WP-A4：解析联动屏同步竖线、底部时间标签与大→小周期纵向区间高亮带。
    static func resolveSynced(
        target: SyncedCrosshairTarget?,
        mapper: CoordinateMapper,
        candles: ArraySlice<KLineCandle>,
        frames: ChartPanelFrames? = nil,
        subCharts: [SubChartRenderData] = []
    ) -> SyncedCrosshairResolved? {
        guard let target,
              let snappedX = resolveSyncedSnappedX(target: target, mapper: mapper, candles: candles) else {
            return nil
        }
        let frame = mapper.viewport.mainChartFrame
        let verticalTop = frames?.mainChart.minY ?? frame.minY
        let verticalBottom = frames?.contentBottomY ?? (subCharts.last?.frame.maxY ?? frame.maxY)
        let verticalLine = CrosshairLines.LineSegment(
            from: CGPoint(x: snappedX, y: verticalTop),
            to: CGPoint(x: snappedX, y: verticalBottom)
        )
        let timeLabel = makeSyncedTimeLabel(
            snappedX: snappedX,
            frame: frame,
            bottomY: verticalBottom,
            timestamp: candles[target.snappedIndex].datetime
        )
        let bandRect = resolveHighlightBandRect(
            range: target.highlightIndexRange,
            mapper: mapper,
            candles: candles,
            frame: frame,
            bottomY: verticalBottom
        )
        return SyncedCrosshairResolved(
            verticalLine: verticalLine,
            timeLabel: timeLabel,
            snappedIndex: target.snappedIndex,
            highlightBandRect: bandRect
        )
    }

    private static func resolveSyncedSnappedX(
        target: SyncedCrosshairTarget,
        mapper: CoordinateMapper,
        candles: ArraySlice<KLineCandle>
    ) -> CGFloat? {
        guard !candles.isEmpty, candles.indices.contains(target.snappedIndex) else { return nil }
        let frame = mapper.viewport.mainChartFrame
        let step = mapper.viewport.geometry.candleStep
        guard frame.width > 0, frame.height > 0, step.isFinite, step > 0 else { return nil }
        let snappedX = mapper.indexToX(target.snappedIndex)
        guard snappedX.isFinite, snappedX >= frame.minX, snappedX <= frame.maxX else { return nil }
        return snappedX
    }

    private static func makeSyncedTimeLabel(
        snappedX: CGFloat,
        frame: CGRect,
        bottomY: CGFloat,
        timestamp: Int64
    ) -> CrosshairResolved.Label {
        let timeWidth: CGFloat = 120
        let timeHeight: CGFloat = 18
        let maxTimeX = max(frame.minX, frame.maxX - timeWidth)
        let timeX = min(max(snappedX - timeWidth / 2, frame.minX), maxTimeX)
        let timeRect = CGRect(x: timeX, y: bottomY - timeHeight, width: timeWidth, height: timeHeight)
        return CrosshairResolved.Label(rect: timeRect, text: Self.formatTimeLabel(timestamp))
    }

    private static func resolveHighlightBandRect(
        range: ClosedRange<Int>?,
        mapper: CoordinateMapper,
        candles: ArraySlice<KLineCandle>,
        frame: CGRect,
        bottomY: CGFloat
    ) -> CGRect? {
        guard let range, range.upperBound > range.lowerBound else {
            return nil
        }
        let visibleStart = candles.startIndex
        let visibleEnd = candles.endIndex - 1
        let clippedStart = max(range.lowerBound, visibleStart)
        let clippedEnd = min(range.upperBound, visibleEnd)
        guard clippedStart <= clippedEnd else {
            return nil
        }

        let step = mapper.viewport.geometry.candleStep
        let rawLeft = (range.lowerBound < visibleStart)
            ? frame.minX
            : (mapper.indexToX(clippedStart) - step * 0.5)
        let rawRight = (range.upperBound > visibleEnd)
            ? frame.maxX
            : (mapper.indexToX(clippedEnd) + step * 0.5)
        let leftX = min(max(rawLeft, frame.minX), frame.maxX)
        let rightX = min(max(rawRight, frame.minX), frame.maxX)
        let width = rightX - leftX
        let height = bottomY - frame.minY
        guard width > 0, height > 0 else {
            return nil
        }
        return CGRect(x: leftX, y: frame.minY, width: width, height: height)
    }
}
