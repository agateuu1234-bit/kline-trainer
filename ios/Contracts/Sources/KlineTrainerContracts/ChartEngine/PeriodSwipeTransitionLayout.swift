// ios/Contracts/Sources/KlineTrainerContracts/ChartEngine/PeriodSwipeTransitionLayout.swift
// B2.6.1 §1.4: 多周期竖滑跟手阻尼与双向传送带位移动画纯函数

import CoreGraphics
import Foundation

public struct PeriodSwipeTransitionPlan: Equatable, Sendable {
    public let exitingPanel: PanelId
    public let liveStartOffsetY: CGFloat
    public let exitingStartOffsetY: CGFloat
    public let exitingEndOffsetY: CGFloat
    public let duration: TimeInterval

    public init(
        exitingPanel: PanelId,
        liveStartOffsetY: CGFloat,
        exitingStartOffsetY: CGFloat,
        exitingEndOffsetY: CGFloat,
        duration: TimeInterval = 0.26
    ) {
        self.exitingPanel = exitingPanel
        self.liveStartOffsetY = liveStartOffsetY
        self.exitingStartOffsetY = exitingStartOffsetY
        self.exitingEndOffsetY = exitingEndOffsetY
        self.duration = duration
    }
}

public enum PeriodSwipeTransitionLayout {
    public static let defaultDuration: TimeInterval = 0.22

    public static func dampedDragOffset(
        rawTranslationY: CGFloat,
        canSwitchInDirection: Bool,
        panelHeight: CGFloat
    ) -> CGFloat {
        guard rawTranslationY.isFinite, panelHeight.isFinite, panelHeight > 0, rawTranslationY != 0 else {
            return 0
        }
        let sign: CGFloat = rawTranslationY < 0 ? -1 : 1
        let absY = abs(rawTranslationY)
        if canSwitchInDirection {
            let linearCap = panelHeight * 0.85
            if absY <= linearCap {
                return sign * absY
            }
            let extra = absY - linearCap
            let tailMax = panelHeight * 0.15
            let tailScale = max(24, tailMax)
            return sign * (linearCap + tailMax * (1 - exp(-extra / tailScale)))
        }
        let maxTravel = panelHeight * 0.18
        let scale = max(80, panelHeight * 0.65)
        return sign * maxTravel * (1 - exp(-absY / scale))
    }

    public static func settleDuration(
        remainingDistance: CGFloat,
        stride: CGFloat,
        velocityY: CGFloat = 0
    ) -> TimeInterval {
        guard remainingDistance.isFinite, stride.isFinite, stride > 0 else {
            return defaultDuration
        }
        let fraction = min(1, max(0, Double(abs(remainingDistance) / stride)))
        let base = 0.15 + 0.08 * fraction
        let absV = velocityY.isFinite ? abs(Double(velocityY)) : 0
        let velocityBoost = min(0.05, max(0, (absV - 400) / 24_000.0))
        return min(0.24, max(0.15, base - velocityBoost))
    }

    public static func incomingBaseOffsetY(
        paneMode: PaneDisplayMode,
        direction: PeriodDirection,
        panelHeight: CGFloat,
        dividerHeight: CGFloat
    ) -> CGFloat? {
        guard panelHeight.isFinite, panelHeight > 0 else {
            return nil
        }
        let safeDivider = (dividerHeight.isFinite && dividerHeight > 0) ? dividerHeight : 0
        switch (paneMode, direction) {
        case (.dual, .toLarger):
            return 2 * (panelHeight + safeDivider)
        case (.dual, .toSmaller):
            return -(panelHeight + safeDivider)
        case (.single, .toLarger):
            return panelHeight
        case (.single, .toSmaller):
            return -panelHeight
        }
    }

    public static func makeTransitionPlan(
        paneMode: PaneDisplayMode,
        swipe: SwipeDirection,
        currentDragOffsetY: CGFloat,
        panelHeight: CGFloat,
        dividerHeight: CGFloat,
        reduceMotion: Bool,
        velocityY: CGFloat = 0
    ) -> PeriodSwipeTransitionPlan? {
        guard !reduceMotion, panelHeight.isFinite, panelHeight > 0 else {
            return nil
        }
        let dragY = currentDragOffsetY.isFinite ? currentDragOffsetY : 0
        let safeDivider = (dividerHeight.isFinite && dividerHeight > 0) ? dividerHeight : 0

        switch (paneMode, swipe) {
        case (.dual, .up):
            let stride = panelHeight + safeDivider
            let liveStart = stride + dragY
            let duration = settleDuration(remainingDistance: liveStart, stride: stride, velocityY: velocityY)
            return PeriodSwipeTransitionPlan(
                exitingPanel: .upper,
                liveStartOffsetY: liveStart,
                exitingStartOffsetY: dragY,
                exitingEndOffsetY: -stride,
                duration: duration
            )
        case (.dual, .down):
            let stride = panelHeight + safeDivider
            let liveStart = -stride + dragY
            let duration = settleDuration(remainingDistance: liveStart, stride: stride, velocityY: velocityY)
            return PeriodSwipeTransitionPlan(
                exitingPanel: .lower,
                liveStartOffsetY: liveStart,
                exitingStartOffsetY: stride + dragY,
                exitingEndOffsetY: 2 * stride,
                duration: duration
            )
        case (.single(let visible), .up):
            let liveStart = panelHeight + dragY
            let duration = settleDuration(remainingDistance: liveStart, stride: panelHeight, velocityY: velocityY)
            return PeriodSwipeTransitionPlan(
                exitingPanel: visible,
                liveStartOffsetY: liveStart,
                exitingStartOffsetY: dragY,
                exitingEndOffsetY: -panelHeight,
                duration: duration
            )
        case (.single(let visible), .down):
            let liveStart = -panelHeight + dragY
            let duration = settleDuration(remainingDistance: liveStart, stride: panelHeight, velocityY: velocityY)
            return PeriodSwipeTransitionPlan(
                exitingPanel: visible,
                liveStartOffsetY: liveStart,
                exitingStartOffsetY: dragY,
                exitingEndOffsetY: panelHeight,
                duration: duration
            )
        }
    }
}
