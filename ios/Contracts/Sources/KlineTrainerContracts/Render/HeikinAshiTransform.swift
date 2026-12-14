// Kline Trainer Swift Contracts — Heikin-Ashi 平均 K 线纯视觉变换与增量缓存
// 仅用于主图与放大镜视觉渲染；撮合价、指标、十字光标与画线锚点严格保持原始 OHLC。

import Foundation

public enum HeikinAshiTransform {
    /// 将原始 OHLC 序列递推转换为 Heikin-Ashi 视觉序列。
    /// 遇到非有限价格时透传原蜡烛并重置递推状态，防止 NaN/Inf 污染后续序列。
    public static func candles(from source: [KLineCandle]) -> [KLineCandle] {
        candles(from: source[...])
    }

    public static func candles(from slice: ArraySlice<KLineCandle>) -> [KLineCandle] {
        guard !slice.isEmpty else { return [] }
        var result: [KLineCandle] = []
        result.reserveCapacity(slice.count)
        var prevOpen: Double?
        var prevClose: Double?
        for c in slice {
            if let transformed = transformCandle(c, prevOpen: prevOpen, prevClose: prevClose) {
                result.append(transformed)
                prevOpen = transformed.open
                prevClose = transformed.close
            } else {
                result.append(c)
                prevOpen = nil
                prevClose = nil
            }
        }
        return result
    }

    /// 从序列起点（`revealed.startIndex`）递推计算至 `visibleRange.upperBound`，
    /// 再切出 `visibleRange`，保证横向滚动视口与非零 `startIndex` 切片均保持精确索引不漂移。
    public static func visibleSlice(
        from revealed: ArraySlice<KLineCandle>,
        visibleRange: Range<Int>,
        lastCandleOverride: KLineCandle? = nil
    ) -> ArraySlice<KLineCandle> {
        guard !revealed.isEmpty, !visibleRange.isEmpty else { return [] }
        let upper = min(revealed.endIndex, visibleRange.upperBound)
        let lower = max(revealed.startIndex, min(visibleRange.lowerBound, upper))
        guard lower < upper else { return [] }

        var transformedPrefix: [KLineCandle] = []
        transformedPrefix.reserveCapacity(upper - revealed.startIndex)
        var prevOpen: Double?
        var prevClose: Double?

        for index in revealed.startIndex..<upper {
            let raw = (index == revealed.endIndex - 1 ? lastCandleOverride : nil) ?? revealed[index]
            if let ha = transformCandle(raw, prevOpen: prevOpen, prevClose: prevClose) {
                transformedPrefix.append(ha)
                prevOpen = ha.open
                prevClose = ha.close
            } else {
                transformedPrefix.append(raw)
                prevOpen = nil
                prevClose = nil
            }
        }

        if revealed.startIndex == 0 {
            return transformedPrefix[lower..<upper]
        }
        // 非零起始下标切片：对齐原绝对索引，避免下游按 `slice.indices` 映射 X 坐标偏移
        let padCount = revealed.startIndex
        var aligned = [KLineCandle](repeating: transformedPrefix[0], count: padCount)
        aligned.append(contentsOf: transformedPrefix)
        return aligned[lower..<upper]
    }

    private static func areAllFinite(_ o: Double, _ h: Double, _ l: Double, _ c: Double) -> Bool {
        o.isFinite && h.isFinite && l.isFinite && c.isFinite
    }

    fileprivate static func transformCandle(
        _ c: KLineCandle,
        prevOpen: Double?,
        prevClose: Double?
    ) -> KLineCandle? {
        guard areAllFinite(c.open, c.high, c.low, c.close) else {
            return nil
        }
        // 先缩放再相加，防止接近 Double.greatestFiniteMagnitude 时中间和溢出成 .infinity
        let haClose = c.open * 0.25 + c.high * 0.25 + c.low * 0.25 + c.close * 0.25
        let haOpen: Double
        if let prevOpen, let prevClose {
            haOpen = prevOpen * 0.5 + prevClose * 0.5
        } else {
            haOpen = c.open * 0.5 + c.close * 0.5
        }
        let haHigh = max(c.high, max(haOpen, haClose))
        let haLow = min(c.low, min(haOpen, haClose))
        guard areAllFinite(haOpen, haHigh, haLow, haClose) else {
            return nil
        }
        return KLineCandle(
            period: c.period,
            datetime: c.datetime,
            open: haOpen,
            high: haHigh,
            low: haLow,
            close: haClose,
            volume: c.volume,
            amount: c.amount,
            ma66: c.ma66,
            bollUpper: c.bollUpper,
            bollMid: c.bollMid,
            bollLower: c.bollLower,
            macdDiff: c.macdDiff,
            macdDea: c.macdDea,
            macdBar: c.macdBar,
            globalIndex: c.globalIndex,
            endGlobalIndex: c.endGlobalIndex
        )
    }
}

/// 120Hz 热路径专用平均 K 线缓存：按 `(PanelId, Period)` 与源数组缓冲区身份缓存不可变 HA 序列，
/// 推进 tick / 回放倒拖 / 滚动缩放均 O(1) 零拷贝切片；进行中 partial 仅重算末根并缓存视口切片，
/// 避免写时复制拷贝整段历史前缀，同时对 4 个 OHLC 字段保持完整 NaN/Inf 重置语义。
@MainActor
public final class HeikinAshiCache {
    private struct PanelKey: Hashable {
        let panel: PanelId
        let period: Period
    }

    private struct LiveWindowKey: Equatable {
        let lower: Int
        let upper: Int
        let currentIdx: Int
        let tail: KLineCandle
    }

    private final class Entry {
        let source: [KLineCandle]
        let finalized: [KLineCandle]
        var lastLiveKey: LiveWindowKey?
        var lastLiveSlice: ArraySlice<KLineCandle> = []

        init(source: [KLineCandle], finalized: [KLineCandle]) {
            self.source = source
            self.finalized = finalized
        }
    }

    private var entries: [PanelKey: Entry] = [:]

    public init() {}

    public func visibleSlice(
        for panel: PanelId,
        period: Period,
        candles: [KLineCandle],
        currentIdx: Int,
        visibleRange: Range<Int>,
        lastCandleOverride: KLineCandle? = nil
    ) -> ArraySlice<KLineCandle> {
        guard !candles.isEmpty,
              candles.indices.contains(currentIdx),
              !visibleRange.isEmpty else {
            return []
        }
        let upper = min(currentIdx + 1, visibleRange.upperBound)
        let lower = max(0, min(visibleRange.lowerBound, upper))
        guard lower < upper else { return [] }

        let key = PanelKey(panel: panel, period: period)
        let entry: Entry
        if let existing = entries[key], Self.sameBackingBuffer(existing.source, candles) {
            entry = existing
        } else {
            let created = Entry(source: candles, finalized: HeikinAshiTransform.candles(from: candles))
            entries[key] = created
            entry = created
        }

        if let lastCandleOverride, upper > currentIdx {
            let liveKey = LiveWindowKey(lower: lower, upper: upper, currentIdx: currentIdx, tail: lastCandleOverride)
            if entry.lastLiveKey == liveKey {
                return entry.lastLiveSlice
            }
            let prevState = Self.finiteState(in: entry.finalized, at: currentIdx - 1)
            let haTail = HeikinAshiTransform.transformCandle(
                lastCandleOverride,
                prevOpen: prevState?.0,
                prevClose: prevState?.1
            ) ?? lastCandleOverride
            // 仅对可见窗口切片就地覆写末根，绝不拷贝 `0..<lower` 历史前缀
            var window = entry.finalized[lower..<upper]
            window[currentIdx] = haTail
            entry.lastLiveKey = liveKey
            entry.lastLiveSlice = window
            return window
        }

        return entry.finalized[lower..<upper]
    }

    public func reset() {
        entries.removeAll()
    }

    private static func sameBackingBuffer(_ lhs: [KLineCandle], _ rhs: [KLineCandle]) -> Bool {
        guard lhs.count == rhs.count, !lhs.isEmpty else { return false }
        return lhs.withUnsafeBufferPointer(\.baseAddress) == rhs.withUnsafeBufferPointer(\.baseAddress)
    }

    private static func finiteState(in array: [KLineCandle], at index: Int) -> (Double, Double)? {
        guard array.indices.contains(index) else { return nil }
        let bar = array[index]
        guard bar.open.isFinite, bar.high.isFinite, bar.low.isFinite, bar.close.isFinite else {
            return nil
        }
        return (bar.open, bar.close)
    }
}
