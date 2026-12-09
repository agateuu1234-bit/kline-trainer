// Kline Trainer Swift Contracts — RFC #3 坐标轴/网格/周期标注 布局（平台无关纯函数）
// Spec: docs/superpowers/specs/2026-06-20-chart-axes-grid-period-design.md
//
// 不 import UIKit：所有几何/文本字符串在 host swift test 真断言（同 CrosshairLayout/MainChartLayout）。
// drawXxx 的 UIKit 描绘薄层在 KLineView+AxisGrid.swift（#if canImport(UIKit)）。
// 全部几何镜像 mapper（priceToY/indexToX/valueToY），不写第二套公式。

import Foundation
import CoreGraphics

/// 坐标轴/网格/周期标注解析结果（单次 draw-time 解析，绘制层消费两遍：网格最前、标签最后）。
struct AxisGridResolved: Equatable, Sendable {
    let gridLines: [AxisGridLayout.LineSegment]   // 水平(价格档/量max/macd0) + 垂直(时间档)
    let priceLabels: [AxisGridLayout.Label]       // 右缘价格刻度
    let timeLabels: [AxisGridLayout.Label]        // 底部时间刻度
    let volumeLabel: AxisGridLayout.Label?        // 量图最大量（万/亿）
    let macdZeroLabel: AxisGridLayout.Label?       // MACD 0 轴
    let periodLabel: AxisGridLayout.Label         // 左上角周期角标
}

enum AxisGridLayout {

    /// 标签盒（rect + text），形状镜像 CrosshairResolved.Label。
    struct Label: Equatable, Sendable {
        let rect: CGRect
        let text: String
    }

    /// 线段（端点），形状镜像 CrosshairLines.LineSegment。
    struct LineSegment: Equatable, Sendable {
        let from: CGPoint
        let to: CGPoint
    }

    private static func makeFormatter(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.timeZone = TrainingSetPeriodSemantics.shanghaiTimeZone
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = format
        return f
    }
    // 每 format 一个不可变 formatter（永不变异 → 无共享可变态、无竞争，spec §3.3 / codex spec-R1/R3）。
    // DateFormatter 在 Xcode16 已 Sendable → 纯 static let（无 nonisolated(unsafe)，否则触发 "unnecessary" 告警）。
    private static let intradayFormatter = makeFormatter("MM-dd HH:mm")  // m3/m15/m60
    private static let dayFormatter      = makeFormatter("yyyy-MM-dd")   // daily/weekly
    private static let monthFormatter    = makeFormatter("yyyy-MM")      // monthly
    private static func formatter(for period: Period) -> DateFormatter {
        switch period {
        case .m1, .m3, .m5, .m15, .m30, .m60: return intradayFormatter
        case .daily, .weekly: return dayFormatter
        case .monthly:        return monthFormatter
        }
    }
    /// 坐标轴时间标签串（internal 供并发压测直调）。
    static func formatTimeLabel(datetime: Int64, period: Period) -> String {
        formatter(for: period).string(from: Date(timeIntervalSince1970: TimeInterval(datetime)))
    }

    private static let maxTicks = 6

    /// 价格刻度 + 对齐的水平网格线（主图）。退化/非有限区间 → 空（守卫，防 log10(0)/除零）。
    static func priceTicks(mapper: CoordinateMapper) -> (labels: [Label], gridLines: [LineSegment]) {
        let lo = mapper.viewport.priceRange.min
        let hi = mapper.viewport.priceRange.max
        let span = hi - lo
        guard span.isFinite, span > 0 else { return ([], []) }
        let frame = mapper.viewport.mainChartFrame
        let labelW: CGFloat = 56, labelH: CGFloat = 16
        let effectiveMaxTicks = max(2, min(maxTicks, Int(floor(max(0, frame.height - 4) / 22))))
        var labels: [Label] = []
        var lines: [LineSegment] = []
        let (values, step) = niceTickValues(lo: lo, hi: hi, maxTicks: effectiveMaxTicks)
        let decimals = max(2, Int(ceil(-log10(step))))   // step<0.01 → 更多小数位；常态 step≥0.01 → 2 位
        for value in values {
            let y = mapper.priceToY(value)
            lines.append(LineSegment(from: CGPoint(x: frame.minX, y: y),
                                     to: CGPoint(x: frame.maxX, y: y)))
            let minOriginY = frame.minY + 2
            let maxOriginY = max(minOriginY, frame.maxY - labelH - 2)
            let clampedY = min(max(y - labelH / 2, minOriginY), maxOriginY)
            let rect = CGRect(x: frame.minX, y: clampedY, width: labelW, height: labelH)
            labels.append(Label(rect: rect, text: String(format: "%.\(decimals)f", value)))
        }
        return (labels, lines)
    }

    /// nice-step：候选 {1,2,5}×10^k 由细到粗，取满足 count≤maxTicks 的最小 step（不超 6 档的最细网格）。
    /// 调用方已保 span>0、有限。极窄区间致空 → 回退单档（区间中点）。
    private static func niceTickValues(lo: Double, hi: Double, maxTicks: Int = maxTicks) -> (values: [Double], step: Double) {
        let span = hi - lo
        let baseExp = Int(floor(log10(span)))
        var candidates: [Double] = []
        for e in (baseExp - 2)...(baseExp + 1) {
            for m in [1.0, 2.0, 5.0] { candidates.append(m * pow(10.0, Double(e))) }
        }
        candidates.sort()
        func count(_ s: Double) -> Double { (hi / s).rounded(.down) - (lo / s).rounded(.up) + 1 }
        var chosen = candidates.last!
        for s in candidates where count(s) <= Double(maxTicks) { chosen = s; break }
        var ticks: [Double] = []
        var v = (lo / chosen).rounded(.up) * chosen        // first = ceil(lo/step)*step
        while v <= hi + chosen * 1e-9 {
            ticks.append(v)
            let next = v + chosen
            if next == v { break }                          // FP 停滞守卫：chosen < ulp(v) 时 v+=chosen 无进展 → 防死循环（生产 ±5% padding 下 chosen≫ulp，不触发）
            v = next
        }
        if ticks.isEmpty { ticks = [(lo + hi) / 2] }        // 防御性兜底（R2-N1；当前 2-decade 阶梯下不触发，细端 count≥~100）
        return (ticks, chosen)
    }

    /// 时间刻度 + 对齐的垂直网格线（贯穿三区）。**用绝对索引**（candles.startIndex + offset；
    /// indexToX 内部减 viewport.startIndex，传 slice-relative 0 会错位 —— 修 spec-review High）。
    static func timeTicks(mapper: CoordinateMapper, candles: ArraySlice<KLineCandle>,
                          period: Period, frames: ChartPanelFrames) -> (labels: [Label], gridLines: [LineSegment]) {
        guard !candles.isEmpty else { return ([], []) }
        let n = candles.count
        let start = candles.startIndex
        var absIndices: [Int] = []
        for k in 0...3 {
            let idx = start + (n - 1) * k / 3      // 整数运算；k 升序故 idx 非降
            if absIndices.last != idx { absIndices.append(idx) }   // 相邻去重（升序足够）
        }
        let labelW: CGFloat = 96, labelH: CGFloat = 16
        var labels: [Label] = []
        var lines: [LineSegment] = []
        for idx in absIndices {
            let x = mapper.indexToX(idx)
            lines.append(LineSegment(from: CGPoint(x: x, y: frames.mainChart.minY),
                                     to: CGPoint(x: x, y: frames.contentBottomY)))
            let rawX = x - labelW / 2
            let clampedX = min(max(rawX, frames.mainChart.minX), frames.mainChart.maxX - labelW)
            let rect = CGRect(x: clampedX, y: frames.contentBottomY - labelH, width: labelW, height: labelH)
            labels.append(Label(rect: rect, text: Self.formatTimeLabel(datetime: candles[idx].datetime, period: period)))
        }
        return (labels, lines)
    }

    /// 量图最大量：水平网格线 + 标签，定位 valueToY(maxVolume)（因 volumeRange 有 2% padding，
    /// 此 y 略低于 frame 顶边——与最高量柱顶对齐，非贴 frame 顶）。
    static func volumeAxis(volumeMapper: IndicatorMapper,
                           candles: ArraySlice<KLineCandle>) -> (label: Label, gridLine: LineSegment)? {
        guard let maxVol = candles.map(\.volume).max() else { return nil }
        let y = volumeMapper.valueToY(Double(maxVol))
        let frame = volumeMapper.frame
        let line = LineSegment(from: CGPoint(x: frame.minX, y: y), to: CGPoint(x: frame.maxX, y: y))
        let labelW: CGFloat = 56, labelH: CGFloat = 14
        let rect = CGRect(x: frame.minX, y: y, width: labelW, height: labelH)   // RFC-B D1：左缘
        return (Label(rect: rect, text: formatVolume(maxVol)), line)
    }

    /// 成交量万/亿格式（≥1e8 亿、≥1e4 万，各一位小数；否则原值）。
    static func formatVolume(_ v: Int64) -> String {
        if v >= 100_000_000 { return String(format: "%.1f亿", Double(v) / 1e8) }
        if v >= 10_000 { return String(format: "%.1f万", Double(v) / 1e4) }
        return "\(v)"
    }

    /// MACD 0 轴：0 落在 valueRange 内 → 线 + "0" 标签；否则 nil。
    static func macdZero(macdMapper: IndicatorMapper) -> (label: Label, gridLine: LineSegment)? {
        let r = macdMapper.valueRange
        guard r.lower <= 0, 0 <= r.upper else { return nil }
        let y = macdMapper.valueToY(0)
        let frame = macdMapper.frame
        let line = LineSegment(from: CGPoint(x: frame.minX, y: y), to: CGPoint(x: frame.maxX, y: y))
        let labelW: CGFloat = 20, labelH: CGFloat = 14
        let rect = CGRect(x: frame.minX, y: y - labelH / 2, width: labelW, height: labelH)
        return (Label(rect: rect, text: "0"), line)
    }

    /// 周期角标（右上角，mainChart 内）。
    static func periodLabel(period: Period, frames: ChartPanelFrames) -> Label {
        let text: String
        switch period {
        case .m1: text = "1分"
        case .m3: text = "3分"
        case .m5: text = "5分"
        case .m15: text = "15分"
        case .m30: text = "30分"
        case .m60: text = "60分"
        case .daily: text = "日"
        case .weekly: text = "周"
        case .monthly: text = "月"
        }
        let pad: CGFloat = 4, w: CGFloat = 44, h: CGFloat = 16
        let rect = CGRect(x: frames.mainChart.maxX - pad - w, y: frames.mainChart.minY + pad, width: w, height: h)
        return Label(rect: rect, text: text)
    }

    /// 单次 draw-time 解析：组装全部部件。candles.isEmpty → nil（绘制层两 pass 都跳过）。
    /// 各部件独立守卫：价格刻度退化→空、MACD 0 不在区间→nil、量图非空→有；周期角标恒在。
    static func resolve(mapper: CoordinateMapper, volumeMapper: IndicatorMapper, macdMapper: IndicatorMapper,
                        candles: ArraySlice<KLineCandle>, period: Period,
                        frames: ChartPanelFrames) -> AxisGridResolved? {
        guard !candles.isEmpty else { return nil }
        let price = priceTicks(mapper: mapper)
        let time = timeTicks(mapper: mapper, candles: candles, period: period, frames: frames)
        let vol = volumeAxis(volumeMapper: volumeMapper, candles: candles)
        let macd = macdZero(macdMapper: macdMapper)
        var gridLines = price.gridLines + time.gridLines
        if let vol { gridLines.append(vol.gridLine) }
        if let macd { gridLines.append(macd.gridLine) }
        return AxisGridResolved(
            gridLines: gridLines,
            priceLabels: price.labels,
            timeLabels: time.labels,
            volumeLabel: vol?.label,
            macdZeroLabel: macd?.label,
            periodLabel: periodLabel(period: period, frames: frames))
    }
}
