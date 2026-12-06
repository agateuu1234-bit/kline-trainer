// 聚合感知 reveal —— 进行中聚合 K 线 partial 合成
// Spec: docs/superpowers/specs/2026-06-15-aggregate-aware-reveal-design.md
//
// 平台无关纯函数：从已揭示 m3 合成进行中聚合 K 线的 partial OHLC/volume，
// 指标/amount nil（D2：vendor 整根指标含未来、不在端上重算），endGlobalIndex=tick（D3）。

import Foundation

public enum PartialAggregateCandle {
    /// 合成进行中聚合 K 线。
    /// - rawStart = 首个 `datetime >= original.datetime` 的 m3（匹配 backend `[open,nextOpen)` 下界；
    ///   对 pre-window predecessor `endGlobalIndex` clamp 到 0 免疫，spec R1-H1）。
    /// - 前置：`m3` 非空、`tick < m3.count`（make() 守）。
    /// - **容损 fail-safe（codex R1-H）**：`start = min(rawStart, tick)` clamp 到 `[0, tick]`。良性数据下
    ///   trigger 已保证 rawStart ≤ tick（clamp 无操作）；恶意/损坏数据（`.m3` datetime 非单调 / 聚合 datetime
    ///   越界）可能令 rawStart > tick → 不再于渲染热路径 trap，而是 fail-closed：`m3[start...tick]` 恒有效
    ///   （不崩）+ 成分恒 ⊆ 已揭示 m3（不渲染 vendor 整根、不泄漏未来）。temporal 一致性的强校验属
    ///   reader/persistence trust-boundary（本渲染 RFC 作用域外）；clamp 使渲染路径对其失效亦安全。
    private static func sanitizedFinite(_ value: Double?) -> Double? {
        guard let value, value.isFinite else { return nil }
        return value
    }

    private static func hasFiniteOHLC(_ candle: KLineCandle) -> Bool {
        candle.open.isFinite && candle.high.isFinite && candle.low.isFinite && candle.close.isFinite
    }

    /// 合成进行中 K 线（支持 `.m1`/`.m3` 等原子时钟）。
    /// 当 `atomic` 缺失/为空、`tick` 越界、`original.endGlobalIndex < 0`、未揭示原子根或 OHLC 非有限时返回 `nil`。
    public static func synthesize(original: KLineCandle,
                                  previousCandle: KLineCandle? = nil,
                                  atomic: [KLineCandle]?,
                                  tick: Int) -> KLineCandle? {
        guard let atomic, !atomic.isEmpty,
              tick >= 0, atomic.indices.contains(tick),
              original.endGlobalIndex >= 0 else {
            return nil
        }
        let clampedEnd = min(tick, atomic.count - 1)
        if original.period == atomic[0].period {
            guard original.endGlobalIndex <= tick, hasFiniteOHLC(original) else {
                return nil
            }
            return KLineCandle(
                period: original.period,
                datetime: original.datetime,
                open: original.open,
                high: original.high,
                low: original.low,
                close: original.close,
                volume: original.volume,
                amount: sanitizedFinite(original.amount),
                ma66: sanitizedFinite(original.ma66),
                bollUpper: sanitizedFinite(original.bollUpper),
                bollMid: sanitizedFinite(original.bollMid),
                bollLower: sanitizedFinite(original.bollLower),
                macdDiff: sanitizedFinite(original.macdDiff),
                macdDea: sanitizedFinite(original.macdDea),
                macdBar: sanitizedFinite(original.macdBar),
                globalIndex: original.globalIndex,
                endGlobalIndex: original.endGlobalIndex
            )
        }
        let start: Int
        let outDatetime: Int64
        if TrainingSetPeriodSemantics.isCloseLabelled(original.period) {
            let rawStart = previousCandle.map { prev in
                atomic.partitioningIndex { $0.datetime > prev.datetime }
            } ?? 0
            guard rawStart <= clampedEnd else {
                return nil
            }
            let isConsistentCloseLabel = atomic.indices.contains(original.endGlobalIndex)
                && original.datetime >= atomic[original.endGlobalIndex].datetime
                && (original.endGlobalIndex + 1 == atomic.count
                    || original.datetime < atomic[original.endGlobalIndex + 1].datetime)
            start = isConsistentCloseLabel ? rawStart : clampedEnd
            outDatetime = isConsistentCloseLabel ? original.datetime : atomic[clampedEnd].datetime
        } else {
            let rawStart = atomic.partitioningIndex { $0.datetime >= original.datetime }
            guard rawStart <= clampedEnd else {
                return nil
            }
            start = rawStart
            outDatetime = original.datetime
        }
        guard start <= clampedEnd, start < atomic.count else {
            return nil
        }
        let constituents = atomic[start ... clampedEnd]
        guard constituents.allSatisfy(hasFiniteOHLC) else {
            return nil
        }
        // 成交量 overflow-safe（codex R2-H）：损坏数据下巨量累加饱和到 Int64.max，不在渲染期 trap。
        var volume: Int64 = 0
        for c in constituents {
            let (sum, overflow) = volume.addingReportingOverflow(c.volume)
            volume = overflow ? .max : sum
        }
        return KLineCandle(
            period: original.period,
            datetime: outDatetime,
            open: constituents.first!.open,
            high: constituents.map(\.high).max()!,
            low: constituents.map(\.low).min()!,
            close: constituents.last!.close,
            volume: volume,
            amount: nil, ma66: nil,
            bollUpper: nil, bollMid: nil, bollLower: nil,
            macdDiff: nil, macdDea: nil, macdBar: nil,
            globalIndex: nil, endGlobalIndex: clampedEnd)
    }

    /// Legacy v2 forwarding wrapper to `synthesize(original:previousCandle:atomic:tick:)`.
    public static func synthesize(original: KLineCandle,
                                  previousCandle: KLineCandle? = nil,
                                  m3: [KLineCandle],
                                  tick: Int) -> KLineCandle? {
        synthesize(original: original, previousCandle: previousCandle, atomic: m3, tick: tick)
    }
}
