import Foundation

/// 按 `(panel, key)` 缓存 `PanelIndicatorSnapshot` 的非观测状态容器。
/// 挂载于 `TrainingEngine` 的 `@ObservationIgnored` 存储属性，避免同周期同参数重复滑动全量重算。
public final class PanelIndicatorCache {

    public struct CacheKey: Equatable, Hashable, Sendable {
        public let period: Period
        public let currentIdx: Int
        public let candleCount: Int
        public let config: ChartIndicatorConfig
        public let partialTimestamp: Int64?
        public let partialOpenBits: UInt64?
        public let partialCloseBits: UInt64?
        public let partialHighBits: UInt64?
        public let partialLowBits: UInt64?
        public let partialVolume: Int64?

        public init(
            period: Period,
            currentIdx: Int,
            candleCount: Int,
            config: ChartIndicatorConfig,
            partialCandle: KLineCandle?
        ) {
            self.period = period
            self.currentIdx = currentIdx
            self.candleCount = candleCount
            self.config = config
            self.partialTimestamp = partialCandle?.datetime
            self.partialOpenBits = partialCandle?.open.bitPattern
            self.partialCloseBits = partialCandle?.close.bitPattern
            self.partialHighBits = partialCandle?.high.bitPattern
            self.partialLowBits = partialCandle?.low.bitPattern
            self.partialVolume = partialCandle?.volume
        }
    }

    private struct Entry {
        let key: CacheKey
        let snapshot: PanelIndicatorSnapshot
    }

    private var entries: [PanelId: Entry] = [:]
    public private(set) var cacheHitCount: Int = 0
    public private(set) var cacheMissCount: Int = 0

    public init() {}

    public func snapshot(
        for panel: PanelId,
        period: Period,
        currentIdx: Int,
        candles: ArraySlice<KLineCandle>,
        config: ChartIndicatorConfig,
        lastCandleOverride: KLineCandle?
    ) -> PanelIndicatorSnapshot {
        var cacheConfig = config.normalized()
        // VPVR is computed over the visible slice in RenderStateBuilder, not by full-history IndicatorCalculator.
        cacheConfig.vpvr = .default
        let key = CacheKey(
            period: period,
            currentIdx: currentIdx,
            candleCount: candles.count,
            config: cacheConfig,
            partialCandle: lastCandleOverride
        )
        if let existing = entries[panel], existing.key == key {
            cacheHitCount += 1
            return existing.snapshot
        }
        cacheMissCount += 1
        let computed = IndicatorCalculator.computeAll(
            candles,
            config: cacheConfig,
            lastCandleOverride: lastCandleOverride
        )
        entries[panel] = Entry(key: key, snapshot: computed)
        return computed
    }

    public func reset() {
        entries.removeAll()
        cacheHitCount = 0
        cacheMissCount = 0
    }
}
