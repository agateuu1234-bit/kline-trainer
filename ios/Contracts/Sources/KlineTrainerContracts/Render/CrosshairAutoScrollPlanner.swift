// ios/Contracts/Sources/KlineTrainerContracts/Render/CrosshairAutoScrollPlanner.swift
// WP-A4: 联动屏越界自动温和滚入纯几何计算（平台无关，严格守卫 <= currentTick）。

import Foundation
import CoreGraphics

enum CrosshairAutoScrollPlanner {

    /// 可视区左右安全边距（根数）：窄视口自动收敛至 0，防止陷入左右反复弹跳。
    static func safeVisibleMargin(visibleCount: Int) -> Int {
        guard visibleCount > 2 else { return 0 }
        return min(max(2, visibleCount / 10), max(0, (visibleCount - 1) / 3))
    }

    /// 若 `targetIndex` 超出当前可视安全区则返回居中目标 `offset`；已在安全区内或非法/越界至未来则返回 `nil`。
    static func targetOffsetIfOutOfBounds(
        targetIndex: Int,
        panelState: PanelViewState,
        candles: [KLineCandle],
        tick: Int,
        bounds: CGRect,
        atomic: [KLineCandle]?
    ) -> CGFloat? {
        guard let ctx = validatedViewport(
            panelState: panelState,
            candles: candles,
            tick: tick,
            bounds: bounds,
            atomic: atomic
        ) else {
            return nil
        }
        guard targetIndex >= 0, targetIndex <= ctx.currentIdx else {
            return nil
        }
        if isWithinSafeVisibleBand(targetIndex: targetIndex, viewport: ctx.viewport, currentIdx: ctx.currentIdx) {
            return nil
        }
        return centeredTargetOffset(
            targetIndex: targetIndex,
            panelState: panelState,
            candleCount: candles.count,
            currentIdx: ctx.currentIdx,
            mainWidth: ctx.viewport.mainChartFrame.width
        )
    }

    private static func validatedViewport(
        panelState: PanelViewState,
        candles: [KLineCandle],
        tick: Int,
        bounds: CGRect,
        atomic: [KLineCandle]?
    ) -> (currentIdx: Int, viewport: ChartViewport)? {
        guard !candles.isEmpty, bounds.width > 0, bounds.height > 0 else { return nil }
        guard let currentIdx = RenderStateBuilder.effectiveCurrentCandleIndex(
            candles: candles,
            tick: tick,
            atomic: atomic
        ) else {
            return nil
        }
        let vp = RenderStateBuilder.makeViewport(
            panelState: panelState,
            candles: candles,
            tick: tick,
            bounds: bounds,
            atomic: atomic
        )
        guard vp.visibleCount > 0,
              vp.geometry.candleStep.isFinite,
              vp.geometry.candleStep > 0 else {
            return nil
        }
        return (currentIdx, vp)
    }

    private static func isPixelVisible(targetIndex: Int, viewport: ChartViewport) -> Bool {
        let frame = viewport.mainChartFrame
        let step = viewport.geometry.candleStep
        guard frame.width > 0, step.isFinite, step > 0 else { return false }
        let rawX = CGFloat(targetIndex - viewport.startIndex) * step + viewport.pixelShift
        guard rawX.isFinite else { return false }
        let edgeInset = min(step * 0.35, 1.0)
        return rawX >= frame.minX + edgeInset && rawX <= frame.maxX - edgeInset
    }

    private static func isWithinSafeVisibleBand(
        targetIndex: Int,
        viewport: ChartViewport,
        currentIdx: Int
    ) -> Bool {
        guard isPixelVisible(targetIndex: targetIndex, viewport: viewport) else {
            return false
        }
        let visibleStart = viewport.startIndex
        let visibleEnd = viewport.startIndex + viewport.visibleCount - 1
        let margin = safeVisibleMargin(visibleCount: viewport.visibleCount)
        let safeLeft = (visibleStart == 0) ? 0 : (visibleStart + margin)
        let safeRight = (visibleEnd >= currentIdx) ? currentIdx : (visibleEnd - margin)
        return targetIndex >= safeLeft && targetIndex <= safeRight
    }

    private static func centeredTargetOffset(
        targetIndex: Int,
        panelState: PanelViewState,
        candleCount: Int,
        currentIdx: Int,
        mainWidth: CGFloat
    ) -> CGFloat? {
        let core = RenderStateBuilder.geometryCore(
            mainFrameWidth: mainWidth,
            rawVisible: panelState.visibleCount,
            candleCount: candleCount,
            currentIdx: currentIdx
        )
        let ob = RenderStateBuilder.offsetBounds(
            mainFrameWidth: mainWidth,
            rawVisible: panelState.visibleCount,
            candleCount: candleCount,
            currentIdx: currentIdx
        )
        let targetVisible = panelState.visibleCount > 0 ? panelState.visibleCount : RenderStateBuilder.defaultVisibleCount
        let desiredStartIndex = targetIndex - targetVisible / 2
        let desiredWholeShift = min(max(core.baseStartIndex - desiredStartIndex, 0), core.upperBound)
        let rawOffset = RenderStateBuilder.roundTripEdge(integer: desiredWholeShift, step: core.candleStep)
        let clampedOffset = min(max(rawOffset, ob.minOffset), ob.maxOffset)
        guard clampedOffset.isFinite, abs(clampedOffset - panelState.offset) > 1e-4 else {
            return nil
        }
        return clampedOffset
    }
}
