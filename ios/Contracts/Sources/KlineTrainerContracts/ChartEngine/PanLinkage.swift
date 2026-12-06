// ios/Contracts/Sources/KlineTrainerContracts/ChartEngine/PanLinkage.swift
// Spec: docs/superpowers/specs/2026-06-20-two-panel-pan-linkage-design.md（RFC #4）
//
// 平台无关纯逻辑：两面板 pan 时间对齐联动的 tick↔offset 跨周期换算。
// 是 RenderStateBuilder.makeViewport 的 offset↔index forward/inverse，**复用其几何**（geometryCore/
// currentCandleIndex/offsetBounds），不重写（D9 单一几何真相）。引擎 propagateLinkage 消费本层。
//
// 决议：D6 follower 经 .offsetApplied 驱动 / D8 follower clamp[0,maxOffset] / M1 clamp 是安全网（跨周期
// wholeShift 可为负，不依赖 wholeShift≥0 保证） / M2 调用点只传 candles+bounds，几何在此内部派生。

import Foundation
import CoreGraphics

enum PanLinkage {

    /// forward：leader 当前 offset → 其右缘可见候选的 `coverageEnd`（毫秒/秒 timestamp）。
    /// 当 `candles` 为空或 leader 尚无任何已开始覆盖 `tick` 的 K 线时返回 `nil`（绝不退化到 epoch `0`）。
    static func rightEdgeCoverageEnd(offset: CGFloat, candles: [KLineCandle], atomic: [KLineCandle],
                                     rawVisible: Int, bounds: CGRect, tick: Int) -> Int64? {
        guard !candles.isEmpty,
              let currentIdx = RenderStateBuilder.effectiveCurrentCandleIndex(
                  candles: candles, tick: tick, atomic: atomic
              ) else { return nil }
        let mainW = ChartPanelFrames.split(in: bounds).mainChart.width
        let core = RenderStateBuilder.geometryCore(mainFrameWidth: mainW, rawVisible: rawVisible,
                                                   candleCount: candles.count, currentIdx: currentIdx)
        guard core.candleStep.isFinite, core.candleStep > 0 else {
            return TrainingSetPeriodSemantics.coverageEnd(candle: candles[currentIdx], atomic: atomic)
        }
        let wholeShift = Int((offset / core.candleStep).rounded(.down))
        let oldestRightEdge = min(core.visibleCount - 1, currentIdx)
        let idx = min(max(currentIdx - wholeShift, oldestRightEdge), currentIdx)
        return TrainingSetPeriodSemantics.coverageEnd(candle: candles[idx], atomic: atomic)
    }

    static func rightEdgeCoverageEnd(offset: CGFloat, candles: [KLineCandle], m3: [KLineCandle],
                                     rawVisible: Int, bounds: CGRect, tick: Int) -> Int64? {
        rightEdgeCoverageEnd(offset: offset, candles: candles, atomic: m3,
                             rawVisible: rawVisible, bounds: bounds, tick: tick)
    }

    /// inverse：目标 `coverageEnd` → follower offset（首个 `coverageEnd >= targetCoverageEnd`），clamp `[minOffset, maxOffset]`。
    static func followerOffset(targetCoverageEnd: Int64, candles: [KLineCandle], atomic: [KLineCandle],
                               rawVisible: Int, bounds: CGRect, tick: Int) -> CGFloat {
        guard !candles.isEmpty,
              let currentIdx = RenderStateBuilder.effectiveCurrentCandleIndex(
                  candles: candles, tick: tick, atomic: atomic
              ) else { return 0 }
        let mainW = ChartPanelFrames.split(in: bounds).mainChart.width
        let rawTargetIdx = candles.partitioningIndex {
            TrainingSetPeriodSemantics.coverageEnd(candle: $0, atomic: atomic) >= targetCoverageEnd
        }
        let targetIdx = min(rawTargetIdx, candles.count - 1)
        let ob = RenderStateBuilder.offsetBounds(mainFrameWidth: mainW, rawVisible: rawVisible,
                                                 candleCount: candles.count, currentIdx: currentIdx)
        guard ob.candleStep.isFinite, ob.candleStep > 0 else { return 0 }
        let wholeShift = currentIdx - targetIdx
        let raw = CGFloat(wholeShift) * ob.candleStep
        return min(max(raw, ob.minOffset), ob.maxOffset)
    }

    static func followerOffset(targetCoverageEnd: Int64, candles: [KLineCandle], m3: [KLineCandle],
                               rawVisible: Int, bounds: CGRect, tick: Int) -> CGFloat {
        followerOffset(targetCoverageEnd: targetCoverageEnd, candles: candles, atomic: m3,
                       rawVisible: rawVisible, bounds: bounds, tick: tick)
    }
}
