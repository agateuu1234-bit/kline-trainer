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

    fileprivate static func transformCandle(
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

/// 120Hz 热路径专用平均 K 线增量缓存：按面板与源序列指纹缓存已定格前缀，
/// 滚动/缩放/十字光标移动时 O(1) 零分配切片；仅在 tick 前进或进行中 partial 更新时增量计算尾部。
@MainActor
public final class HeikinAshiCache {
    private struct PanelKey: Hashable {
        let panel: PanelId
        let period: Period
    }

    private struct SourceFingerprint: Equatable {
        let count: Int
        let firstDatetime: Int64?
        let firstClose: Double?
    }

    private struct Entry {
        var fingerprint: SourceFingerprint
        var finalized: [KLineCandle]
        var liveOverlay: [KLineCandle]
        var liveOverlayIndex: Int?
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
        let fp = SourceFingerprint(
            count: candles.count,
            firstDatetime: candles.first?.datetime,
            firstClose: candles.first?.close
        )
        var currentEntry = entries[key]
            .flatMap { $0.fingerprint == fp ? $0 : nil }
            ?? Entry(fingerprint: fp, finalized: [], liveOverlay: [], liveOverlayIndex: nil)

        let finalizedTargetCount = (lastCandleOverride != nil) ? currentIdx : (currentIdx + 1)
        extendFinalized(&currentEntry.finalized, source: candles, targetCount: finalizedTargetCount)

        if let lastCandleOverride {
            // partial 仅影响 currentIdx 这一根：若该根不在当前视口内，直接零拷贝返回已定格切片
            if upper <= currentIdx {
                entries[key] = currentEntry
                return currentEntry.finalized[lower..<upper]
            }
            syncLiveOverlay(
                &currentEntry.liveOverlay,
                liveIndex: &currentEntry.liveOverlayIndex,
                finalized: currentEntry.finalized,
                tailRaw: lastCandleOverride,
                currentIdx: currentIdx
            )
            entries[key] = currentEntry
            return currentEntry.liveOverlay[lower..<upper]
        }

        entries[key] = currentEntry
        return currentEntry.finalized[lower..<upper]
    }

    public func reset() {
        entries.removeAll()
    }

    private func extendFinalized(
        _ finalized: inout [KLineCandle],
        source: [KLineCandle],
        targetCount: Int
    ) {
        guard finalized.count < targetCount else { return }
        finalized.reserveCapacity(targetCount)
        var prevState = finiteState(in: finalized, at: finalized.count - 1)
        for idx in finalized.count..<targetCount {
            let raw = source[idx]
            if let ha = HeikinAshiTransform.transformCandle(raw, prevOpen: prevState?.0, prevClose: prevState?.1) {
                finalized.append(ha)
                prevState = (ha.open, ha.close)
            } else {
                finalized.append(raw)
                prevState = nil
            }
        }
    }

    private func syncLiveOverlay(
        _ liveOverlay: inout [KLineCandle],
        liveIndex: inout Int?,
        finalized: [KLineCandle],
        tailRaw: KLineCandle,
        currentIdx: Int
    ) {
        if liveIndex != currentIdx || liveOverlay.count != currentIdx + 1 {
            liveOverlay.removeAll(keepingCapacity: true)
            liveOverlay.reserveCapacity(currentIdx + 1)
            liveOverlay.append(contentsOf: finalized.prefix(currentIdx))
            liveOverlay.append(tailRaw)
            liveIndex = currentIdx
        }
        let prevState = finiteState(in: finalized, at: currentIdx - 1)
        liveOverlay[currentIdx] = HeikinAshiTransform.transformCandle(
            tailRaw,
            prevOpen: prevState?.0,
            prevClose: prevState?.1
        ) ?? tailRaw
    }

    private func finiteState(in array: [KLineCandle], at index: Int) -> (Double, Double)? {
        guard array.indices.contains(index) else { return nil }
        let bar = array[index]
        guard bar.open.isFinite, bar.close.isFinite else { return nil }
        return (bar.open, bar.close)
    }
}
