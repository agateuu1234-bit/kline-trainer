// Kline Trainer Swift Contracts — C5 交易标记布局纯函数（平台无关）
// Spec: kline_trainer_modules_v1.4.md §C5 L1298-1313 + plan v1.5 §4.3 L753-771
//
// D2：spec L1311 字面 `candles.binarySearchFirst { ... }`；BinarySearch util 名 `partitioningIndex`。
//     本文件直接用 partitioningIndex，不新增 alias（参 BinarySearch.swift L4 注释）。
// D9：findCandleIndex 返回 nil 时跳过该 marker。
// D10：dot center = (indexToX(idx), priceToY(candle.close))，锚到收盘价 Y。

import Foundation
import CoreGraphics

/// 单个 marker 的可绘几何（dot center + B/S 字母方向 + 该锚定 K 线 index 给 caller 调试）。
struct MarkerPlacement: Equatable, Sendable {
    let center: CGPoint
    let direction: TradeDirection
    let candleIndex: Int
}

enum MarkersLayout {

    /// 精确二分谓词：当提供原子序列且 tick 在界内时按覆盖边界与起点语义定位；
    /// 否则回退首个 endGlobalIndex >= marker.globalTick（兼容无原子序列纯切片单测）。
    static func findCandleIndex(for marker: TradeMarker,
                                in candles: ArraySlice<KLineCandle>,
                                atomic: [KLineCandle]?) -> Int? {
        if let atomic, atomic.indices.contains(marker.globalTick) {
            return TrainingSetPeriodSemantics.resolveCandidateAndCoverage(
                in: candles, atomic: atomic, tick: marker.globalTick
            )
        }
        let idx = candles.partitioningIndex { $0.endGlobalIndex >= marker.globalTick }
        return idx < candles.endIndex ? idx : nil
    }

    static func findCandleIndex(for marker: TradeMarker,
                                in candles: ArraySlice<KLineCandle>,
                                m3: [KLineCandle]? = nil) -> Int? {
        findCandleIndex(for: marker, in: candles, atomic: m3)
    }

    /// 遍历 markers，对每个 marker 找候选 K 线，跳过越界（D9），构造 placements。
    /// dot center 锚到 (indexToX(idx), priceToY(candle.close))，per D10 + plan v1.5 §4.3 L767。
    static func markerPlacements(mapper: CoordinateMapper,
                                 markers: [TradeMarker],
                                 candles: ArraySlice<KLineCandle>,
                                 atomic: [KLineCandle]?) -> [MarkerPlacement] {
        var out: [MarkerPlacement] = []
        out.reserveCapacity(markers.count)
        for marker in markers {
            guard let idx = findCandleIndex(for: marker, in: candles, atomic: atomic) else { continue }
            let candle = candles[idx]
            let center = CGPoint(x: mapper.indexToX(idx),
                                 y: mapper.priceToY(candle.close))
            out.append(MarkerPlacement(center: center,
                                       direction: marker.direction,
                                       candleIndex: idx))
        }
        return out
    }

    static func markerPlacements(mapper: CoordinateMapper,
                                 markers: [TradeMarker],
                                 candles: ArraySlice<KLineCandle>,
                                 m3: [KLineCandle]? = nil) -> [MarkerPlacement] {
        markerPlacements(mapper: mapper, markers: markers, candles: candles, atomic: m3)
    }

    /// 将预先解析好的 ResolvedMarker 列表投影到主图坐标（RenderStateBuilder.make 直通路径）。
    static func resolvedPlacements(mapper: CoordinateMapper,
                                   resolvedMarkers: [ResolvedMarker],
                                   candles: ArraySlice<KLineCandle>) -> [MarkerPlacement] {
        var out: [MarkerPlacement] = []
        out.reserveCapacity(resolvedMarkers.count)
        for rm in resolvedMarkers {
            guard candles.indices.contains(rm.candleIndex) else { continue }
            let candle = candles[rm.candleIndex]
            let center = CGPoint(x: mapper.indexToX(rm.candleIndex),
                                 y: mapper.priceToY(candle.close))
            out.append(MarkerPlacement(center: center,
                                       direction: rm.direction,
                                       candleIndex: rm.candleIndex))
        }
        return out
    }
}
