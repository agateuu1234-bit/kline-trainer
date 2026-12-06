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
    public let volumeChart: CGRect
    public let macdChart: CGRect

    public init(mainChart: CGRect, volumeChart: CGRect, macdChart: CGRect) {
        self.mainChart = mainChart
        self.volumeChart = volumeChart
        self.macdChart = macdChart
    }

    /// 动态按激活副图数量拆分区域：
    /// - 0 副图：100% 主图，空副图区退化为贴底零高矩形 `CGRect(minX, maxY, width, 0)`，保持 `macdChart.maxY == rect.maxY` 不变量
    /// - 1 副图：75% 主图 + 25% 副图1，`macdChart` 退化为贴底零高矩形以维持竖直网格线与十字星竖线贯穿全图
    /// - 2 副图：60% 主图 + 15% 副图1 + 25% 副图2
    public static func split(in rect: CGRect, subChartCount: Int) -> ChartPanelFrames {
        let bottomAnchor = CGRect(x: rect.minX, y: rect.maxY, width: rect.width, height: 0)
        switch subChartCount {
        case ...0:
            return ChartPanelFrames(mainChart: rect, volumeChart: bottomAnchor, macdChart: bottomAnchor)
        case 1:
            let mainH = rect.height * 0.75
            let subH = rect.height - mainH
            let main = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: mainH)
            let sub = CGRect(x: rect.minX, y: rect.minY + mainH, width: rect.width, height: subH)
            return ChartPanelFrames(mainChart: main, volumeChart: sub, macdChart: bottomAnchor)
        default:
            let mainH = rect.height * 0.60
            let volH = rect.height * 0.15
            let macdH = rect.height * 0.25
            let main = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: mainH)
            let vol = CGRect(x: rect.minX, y: rect.minY + mainH, width: rect.width, height: volH)
            let macd = CGRect(x: rect.minX, y: rect.minY + mainH + volH, width: rect.width, height: macdH)
            return ChartPanelFrames(mainChart: main, volumeChart: vol, macdChart: macd)
        }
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
        guard !candles.isEmpty else { return PriceRange(min: 0, max: 1) }
        var lo = Double.infinity
        var hi = -Double.infinity
        for c in candles {
            if c.low.isFinite { lo = Swift.min(lo, c.low) }
            if c.high.isFinite { hi = Swift.max(hi, c.high) }
        }
        for value in overlayValues where value.isFinite {
            lo = Swift.min(lo, value)
            hi = Swift.max(hi, value)
        }
        guard lo.isFinite, hi.isFinite else { return PriceRange(min: 0, max: 1) }
        return paddedRange(lo: lo, hi: hi)
    }

    private static func paddedRange(lo: Double, hi: Double) -> PriceRange {
        let span = hi - lo
        if span > 0 {
            return PriceRange(min: lo - span * bottomPaddingRatio, max: hi + span * topPaddingRatio)
        }
        let pad = Swift.max(abs(lo) * bottomPaddingRatio, 1e-6)
        return PriceRange(min: lo - pad, max: hi + pad)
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
}
