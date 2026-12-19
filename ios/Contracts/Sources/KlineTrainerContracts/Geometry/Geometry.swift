// Kline Trainer Swift Contracts — C1a Geometry
// Spec: kline_trainer_modules_v1.4.md §C1a + kline_trainer_plan_v1.5.md §3
// Design doc: docs/superpowers/specs/2026-04-30-c1a-geometry-design.md

import Foundation
import CoreGraphics

// MARK: - 几何 + 面板

public struct ChartGeometry: Equatable, Sendable {
    public let candleStep: CGFloat
    public let candleWidth: CGFloat
    public let gap: CGFloat

    public init(candleStep: CGFloat, candleWidth: CGFloat, gap: CGFloat) {
        self.candleStep = candleStep
        self.candleWidth = candleWidth
        self.gap = gap
    }
}

public struct ChartPanelFrames: Equatable, Sendable {
    public let mainChart: CGRect
    public let subCharts: [CGRect]
    public let volumeChart: CGRect
    public let macdChart: CGRect

    /// 最底部可见图表面板 Y 坐标（用于贯穿竖线与时间轴底缘对齐）。
    public var contentBottomY: CGFloat {
        subCharts.last?.maxY ?? max(mainChart.maxY, macdChart.maxY)
    }

    public init(mainChart: CGRect, volumeChart: CGRect, macdChart: CGRect) {
        self.mainChart = mainChart
        self.volumeChart = volumeChart
        self.macdChart = macdChart
        self.subCharts = [volumeChart, macdChart].filter { $0.height > 0 }
    }

    public init(mainChart: CGRect, subCharts: [CGRect]) {
        self.mainChart = mainChart
        self.subCharts = subCharts
        let bottomAnchor = CGRect(
            x: mainChart.minX,
            y: subCharts.last?.maxY ?? mainChart.maxY,
            width: mainChart.width,
            height: 0
        )
        self.volumeChart = subCharts.first ?? bottomAnchor
        self.macdChart = subCharts.count >= 2 ? subCharts[1] : bottomAnchor
    }

    /// 动态按激活副图数量拆分区域（支持 0~4 副图，超过 4 安全夹紧到 4）：
    /// - 0 副图：100% 主图，空副图区退化为贴底零高矩形 `CGRect(minX, maxY, width, 0)`，保持 `contentBottomY == rect.maxY` 不变量
    /// - 1 副图：75% 主图 + 25% 副图1
    /// - 2 副图：60% 主图 + 15% 副图1 + 25% 副图2（保持既有 60/15/25 契约）
    /// - 3 副图：46% 主图 + 18% × 3 副图
    /// - 4 副图：40% 主图 + 15% × 4 副图
    public static func split(in rect: CGRect, subChartCount: Int) -> ChartPanelFrames {
        let clampedCount = min(max(subChartCount, 0), SubChartCapacityPolicy.fullCapacityMax)
        switch clampedCount {
        case 0:
            return ChartPanelFrames(mainChart: rect, subCharts: [])
        case 1:
            let mainH = rect.height * 0.75
            let subH = rect.height - mainH
            let main = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: mainH)
            let sub = CGRect(x: rect.minX, y: rect.minY + mainH, width: rect.width, height: subH)
            return ChartPanelFrames(mainChart: main, subCharts: [sub])
        case 2:
            let mainH = rect.height * 0.60
            let volH = rect.height * 0.15
            let macdH = rect.height - mainH - volH
            let main = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: mainH)
            let vol = CGRect(x: rect.minX, y: rect.minY + mainH, width: rect.width, height: volH)
            let macd = CGRect(x: rect.minX, y: rect.minY + mainH + volH, width: rect.width, height: macdH)
            return ChartPanelFrames(mainChart: main, subCharts: [vol, macd])
        case 3:
            let mainH = rect.height * 0.46
            let subH = rect.height * 0.18
            return splitUniform(rect: rect, mainHeight: mainH, subHeight: subH, count: 3)
        default:
            let mainH = rect.height * 0.40
            let subH = rect.height * 0.15
            return splitUniform(rect: rect, mainHeight: mainH, subHeight: subH, count: 4)
        }
    }

    private static func splitUniform(
        rect: CGRect,
        mainHeight: CGFloat,
        subHeight: CGFloat,
        count: Int
    ) -> ChartPanelFrames {
        let main = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: mainHeight)
        var subs: [CGRect] = []
        subs.reserveCapacity(count)
        var cursorY = rect.minY + mainHeight
        for idx in 0..<count {
            let h = (idx == count - 1) ? max(0, rect.maxY - cursorY) : subHeight
            subs.append(CGRect(x: rect.minX, y: cursorY, width: rect.width, height: h))
            cursorY += h
        }
        return ChartPanelFrames(mainChart: main, subCharts: subs)
    }

    /// 60/15/25 纵向堆叠（向后兼容 2 副图）
    public static func split(in rect: CGRect) -> ChartPanelFrames {
        split(in: rect, subChartCount: 2)
    }
}

// MARK: - 非退化值域（副图 mapper 用）

public struct NonDegenerateRange: Equatable, Sendable {
    public let lower: Double
    public let upper: Double                    // 强制 upper > lower（无 public init，外部只能走 .make）

    /// modules L924-925 字面：empty / 全等值都返回可用 range
    /// 退化 fallback (lower==upper) 走 single-value padding 路径，保 span > 0 不变量
    public static func make(values: [Double],
                            fallback: ClosedRange<Double> = 0.0...1.0,
                            paddingRatio: Double = 0.02) -> NonDegenerateRange {
        guard let minV = values.min(), let maxV = values.max() else {
            let lo = fallback.lowerBound
            let hi = fallback.upperBound
            if lo == hi {
                let pad = max(abs(lo) * paddingRatio, 1e-6)
                return NonDegenerateRange(lower: lo - pad, upper: hi + pad)
            }
            return NonDegenerateRange(lower: lo, upper: hi)
        }
        if minV == maxV {
            let pad = max(abs(minV) * paddingRatio, 1e-6)
            return NonDegenerateRange(lower: minV - pad, upper: maxV + pad)
        }
        let span = maxV - minV
        let pad = span * paddingRatio
        return NonDegenerateRange(lower: minV - pad, upper: maxV + pad)
    }

    public var span: Double { upper - lower }
}

// MARK: - 价格值域

public struct PriceRange: Equatable, Sendable {
    public let min: Double
    public let max: Double

    public init(min: Double, max: Double) {
        self.min = min
        self.max = max
    }

    /// 可见振幅上下留白比例（底部 8%，顶部 14% 以为最高 K 线及顶部点选预留足够交互空间；平盘退化区间仍按底部比例对称兜底）
    static let topPaddingRatio: Double = 0.14
    static let bottomPaddingRatio: Double = 0.08
    /// 主图叠加指标向蜡烛实体上下扩展的最大幅度比例（相对可见蜡烛振幅，防止 ENV ±6% 等宽幅叠加把 K 线压缩成细绳）
    public static let defaultMainOverlayExpansionRatio: Double = 0.30

    /// 计算可见区间（蜡烛 + BOLL + MA66）价格值域，按可见振幅 (hi - lo) 上下留白；
    /// hi == lo 退化区间沿用 NonDegenerateRange 对称兜底保 span > 0。
    public static func calculate(from candles: ArraySlice<KLineCandle>) -> PriceRange {
        guard !candles.isEmpty else { return PriceRange(min: 0, max: 1) }
        var lo = candles.first?.low ?? 0
        var hi = candles.first?.high ?? 1
        for c in candles {
            lo = Swift.min(lo, c.low)
            hi = Swift.max(hi, c.high)
            if let bu = c.bollUpper { hi = Swift.max(hi, bu) }
            if let bl = c.bollLower { lo = Swift.min(lo, bl) }
            if let ma = c.ma66 { hi = Swift.max(hi, ma); lo = Swift.min(lo, ma) }
        }
        return paddedRange(lo: lo, hi: hi)
    }

    /// 按裸 K 蜡烛与动态传入的激活叠加值扩幅（显式忽略蜡烛遗留 ma66/boll 字段）。
    public static func calculate(from candles: ArraySlice<KLineCandle>, overlayValues: [Double]) -> PriceRange {
        calculate(from: candles, overlayValues: overlayValues, maxOverlayExpansionRatio: nil)
    }

    /// 按裸 K 蜡烛与动态传入的激活叠加值扩幅；传入 `maxOverlayExpansionRatio` 时将单个叠加极值对纵轴的撑宽限制在
    /// `[candleLo - baseSpan * ratio, candleHi + baseSpan * ratio]`，保证 K 线在任何窄振幅行情下维持清晰纵向高度。
    public static func calculate(
        from candles: ArraySlice<KLineCandle>,
        overlayValues: [Double],
        maxOverlayExpansionRatio: Double?
    ) -> PriceRange {
        guard !candles.isEmpty else { return PriceRange(min: 0, max: 1) }
        var candleLo = Double.infinity
        var candleHi = -Double.infinity
        for c in candles {
            if c.low.isFinite { candleLo = Swift.min(candleLo, c.low) }
            if c.high.isFinite { candleHi = Swift.max(candleHi, c.high) }
        }
        guard candleLo.isFinite, candleHi.isFinite else { return PriceRange(min: 0, max: 1) }

        var lo = candleLo
        var hi = candleHi
        if let ratio = maxOverlayExpansionRatio, ratio.isFinite, ratio >= 0 {
            let candleHalfSpan = candleHi * 0.5 - candleLo * 0.5
            let baseHalfSpan = candleHalfSpan > 0 ? candleHalfSpan : Swift.max(abs(candleHi) * 0.0025, 5e-7)
            let rawAllowance = baseHalfSpan * 2.0 * ratio
            let allowance = rawAllowance.isFinite ? rawAllowance : Double.greatestFiniteMagnitude
            let allowedLo = clampedFinite(candleLo - allowance)
            let allowedHi = clampedFinite(candleHi + allowance)
            for value in overlayValues where value.isFinite {
                let clamped = Swift.min(Swift.max(value, allowedLo), allowedHi)
                lo = Swift.min(lo, clamped)
                hi = Swift.max(hi, clamped)
            }
        } else {
            for value in overlayValues where value.isFinite {
                lo = Swift.min(lo, value)
                hi = Swift.max(hi, value)
            }
        }
        return paddedRange(lo: lo, hi: hi)
    }

    private static func clampedFinite(_ value: Double) -> Double {
        if value.isFinite { return value }
        return value.sign == .minus ? -Double.greatestFiniteMagnitude : Double.greatestFiniteMagnitude
    }

    private static func paddedRange(lo: Double, hi: Double) -> PriceRange {
        guard lo.isFinite, hi.isFinite else { return PriceRange(min: 0, max: 1) }
        let orderedLo = Swift.min(lo, hi)
        let orderedHi = Swift.max(lo, hi)
        let mid = orderedLo * 0.5 + orderedHi * 0.5
        let halfSpan = orderedHi * 0.5 - orderedLo * 0.5
        let flatTolerance = Swift.max(abs(mid) * 1e-9, 1e-12)
        if halfSpan > flatTolerance * 0.5 {
            let span = orderedHi - orderedLo
            if span.isFinite {
                let rawMin = orderedLo - span * bottomPaddingRatio
                let rawMax = orderedHi + span * topPaddingRatio
                let finalMin = rawMin.isFinite ? rawMin : -Double.greatestFiniteMagnitude
                let finalMax = rawMax.isFinite ? rawMax : Double.greatestFiniteMagnitude
                return PriceRange(min: finalMin, max: Swift.max(finalMax, finalMin.nextUp))
            }
            return PriceRange(min: orderedLo, max: orderedHi)
        }
        let rawPad = Swift.max(abs(mid) * bottomPaddingRatio, 1e-6)
        let pad = rawPad.isFinite ? rawPad : Double.greatestFiniteMagnitude * bottomPaddingRatio
        var finalMin = mid - pad
        var finalMax = mid + pad
        if !finalMin.isFinite { finalMin = -Double.greatestFiniteMagnitude }
        if !finalMax.isFinite { finalMax = Double.greatestFiniteMagnitude }
        if finalMin >= finalMax {
            if finalMax >= Double.greatestFiniteMagnitude {
                finalMax = Double.greatestFiniteMagnitude
                finalMin = Swift.min(orderedLo, finalMax * (1.0 - bottomPaddingRatio))
            } else {
                finalMin = -Double.greatestFiniteMagnitude
                finalMax = Swift.max(orderedHi, finalMin * (1.0 - bottomPaddingRatio))
            }
        }
        return PriceRange(min: finalMin, max: finalMax)
    }
}

// MARK: - 视口

public struct ChartViewport: Equatable, Sendable {
    public let startIndex: Int
    public let visibleCount: Int
    public let pixelShift: CGFloat
    public let geometry: ChartGeometry
    public let priceRange: PriceRange
    public let mainChartFrame: CGRect

    public init(startIndex: Int, visibleCount: Int, pixelShift: CGFloat,
                geometry: ChartGeometry, priceRange: PriceRange, mainChartFrame: CGRect) {
        self.startIndex = startIndex
        self.visibleCount = visibleCount
        self.pixelShift = pixelShift
        self.geometry = geometry
        self.priceRange = priceRange
        self.mainChartFrame = mainChartFrame
    }
}

// MARK: - 坐标映射

public struct CoordinateMapper: Equatable, Sendable {
    public let viewport: ChartViewport
    public let displayScale: CGFloat

    public init(viewport: ChartViewport, displayScale: CGFloat) {
        self.viewport = viewport
        self.displayScale = displayScale
    }

    /// pixelShift 符号契约：pixelShift > 0 = candles 向右平移 pixelShift 像素（亚像素 pan offset）
    /// indexToX 加 pixelShift；xToIndex 减 pixelShift（symmetric round-trip）
    public func indexToX(_ index: Int) -> CGFloat {
        let raw = CGFloat(index - viewport.startIndex) * viewport.geometry.candleStep + viewport.pixelShift
        return (raw * displayScale).rounded(.toNearestOrAwayFromZero) / displayScale
    }

    public func priceToY(_ price: Double) -> CGFloat {
        let frame = viewport.mainChartFrame
        let span = viewport.priceRange.max - viewport.priceRange.min
        let ratio = (price - viewport.priceRange.min) / span
        let raw = frame.maxY - CGFloat(ratio) * frame.height
        return (raw * displayScale).rounded(.toNearestOrAwayFromZero) / displayScale
    }

    /// verify-and-correct：先算 approx，再用 rounded indexToX 做 boundary classifier 修正±1。
    /// 保 indexToX(xToIndex(indexToX(i))) round-trip 恒等，独立于 fractional pixelShift / candleStep / displayScale。
    public func xToIndex(_ x: CGFloat) -> Int {
        let logical = x - viewport.pixelShift
        let approx = viewport.startIndex + Int((logical / viewport.geometry.candleStep).rounded(.down))
        if indexToX(approx + 1) <= x {
            return approx + 1
        }
        if indexToX(approx) > x {
            return approx - 1
        }
        return approx
    }

    /// 就近吸附到最近 K 线中心（同 CrosshairLayout.snappedCandleIndex 语义）。
    /// 先以 round((x - pixelShift) / candleStep) 定种子，再在 {seed-1, seed, seed+1} 中
    /// 取距 rounded `indexToX` 最近者（严格 `<`，等距偏向较小 index）。
    public func nearestIndex(forX x: CGFloat) -> Int {
        let step = viewport.geometry.candleStep
        guard step.isFinite, step > 0, x.isFinite else { return viewport.startIndex }
        let logical = x - viewport.pixelShift
        let seed = viewport.startIndex + Int((logical / step).rounded(.toNearestOrAwayFromZero))
        var best = seed - 1
        var bestDist = abs(indexToX(seed - 1) - x)
        for cand in [seed, seed + 1] {
            let d = abs(indexToX(cand) - x)
            if d < bestDist {
                best = cand
                bestDist = d
            }
        }
        return best
    }

    public func yToPrice(_ y: CGFloat) -> Double {
        let frame = viewport.mainChartFrame
        let ratio = Double((frame.maxY - y) / frame.height)
        return viewport.priceRange.min + ratio * (viewport.priceRange.max - viewport.priceRange.min)
    }
}

public struct IndicatorMapper: Equatable, Sendable {
    public let frame: CGRect
    public let valueRange: NonDegenerateRange
    public let geometry: ChartGeometry
    public let viewport: ChartViewport
    public let displayScale: CGFloat

    public init(frame: CGRect, valueRange: NonDegenerateRange,
                geometry: ChartGeometry, viewport: ChartViewport, displayScale: CGFloat) {
        self.frame = frame
        self.valueRange = valueRange
        self.geometry = geometry
        self.viewport = viewport
        self.displayScale = displayScale
    }

    /// pixelShift 与 CoordinateMapper 同符号契约：通过 viewport.pixelShift 平移
    public func indexToX(_ index: Int) -> CGFloat {
        let raw = CGFloat(index - viewport.startIndex) * geometry.candleStep + viewport.pixelShift
        return (raw * displayScale).rounded(.toNearestOrAwayFromZero) / displayScale
    }

    public func valueToY(_ value: Double) -> CGFloat {
        let ratio = (value - valueRange.lower) / valueRange.span    // span > 0 when constructed via .make (外部 caller 契约 — 见 design doc §Residuals #9)
        let raw = frame.maxY - CGFloat(ratio) * frame.height
        return (raw * displayScale).rounded(.toNearestOrAwayFromZero) / displayScale
    }

    /// B2.6 §1.3: 从副图 Y 坐标反算指标数值（镜像 CoordinateMapper.yToPrice）。
    public func yToValue(_ y: CGFloat) -> Double {
        guard frame.height > 0 else { return valueRange.lower }
        let ratio = Double((frame.maxY - y) / frame.height)
        return valueRange.lower + ratio * valueRange.span
    }
}
