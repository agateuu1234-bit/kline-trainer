// Kline Trainer Swift Contracts — Heikin-Ashi 平均 K 线纯视觉变换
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
            let transformed = transformCandle(c, prevOpen: prevOpen, prevClose: prevClose)
            if let transformed {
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
    /// 再切出 `visibleRange`，保证横向滚动视口时已披露的历史平均 K 线形态完全稳定不漂移。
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

        let offsetLower = lower - revealed.startIndex
        let offsetUpper = upper - revealed.startIndex
        return transformedPrefix[offsetLower..<offsetUpper]
    }

    private static func transformCandle(
        _ c: KLineCandle,
        prevOpen: Double?,
        prevClose: Double?
    ) -> KLineCandle? {
        guard c.open.isFinite, c.high.isFinite, c.low.isFinite, c.close.isFinite else {
            return nil
        }
        let haClose = (c.open + c.high + c.low + c.close) * 0.25
        let haOpen: Double
        if let prevOpen, let prevClose {
            haOpen = (prevOpen + prevClose) * 0.5
        } else {
            haOpen = (c.open + c.close) * 0.5
        }
        let haHigh = max(c.high, max(haOpen, haClose))
        let haLow = min(c.low, min(haOpen, haClose))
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
