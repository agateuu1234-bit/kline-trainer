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
    public static let defaultDuration: TimeInterval = 0.26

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
        let maxTravel: CGFloat
        let scale: CGFloat
        if canSwitchInDirection {
            maxTravel = panelHeight * 0.32
            scale = max(60, panelHeight * 0.45)
        } else {
            maxTravel = panelHeight * 0.14
            scale = max(48, panelHeight * 0.35)
        }
        return sign * maxTravel * (1 - exp(-absY / scale))
    }

    public static func makeTransitionPlan(
        paneMode: PaneDisplayMode,
        swipe: SwipeDirection,
        currentDragOffsetY: CGFloat,
        panelHeight: CGFloat,
        dividerHeight: CGFloat,
        reduceMotion: Bool
    ) -> PeriodSwipeTransitionPlan? {
        guard !reduceMotion, panelHeight.isFinite, panelHeight > 0 else {
            return nil
        }
        let dragY = currentDragOffsetY.isFinite ? currentDragOffsetY : 0
        let safeDivider = (dividerHeight.isFinite && dividerHeight > 0) ? dividerHeight : 0

        switch (paneMode, swipe) {
        case (.dual, .up):
            let stride = panelHeight + safeDivider
            return PeriodSwipeTransitionPlan(
                exitingPanel: .upper,
                liveStartOffsetY: stride + dragY,
                exitingStartOffsetY: dragY,
                exitingEndOffsetY: -stride,
                duration: defaultDuration
            )
        case (.dual, .down):
            let stride = panelHeight + safeDivider
            return PeriodSwipeTransitionPlan(
                exitingPanel: .lower,
                liveStartOffsetY: -stride + dragY,
                exitingStartOffsetY: stride + dragY,
                exitingEndOffsetY: 2 * stride,
                duration: defaultDuration
            )
        case (.single(let visible), .up):
            return PeriodSwipeTransitionPlan(
                exitingPanel: visible,
                liveStartOffsetY: panelHeight + dragY,
                exitingStartOffsetY: dragY,
                exitingEndOffsetY: -panelHeight,
                duration: defaultDuration
            )
        case (.single(let visible), .down):
            return PeriodSwipeTransitionPlan(
                exitingPanel: visible,
                liveStartOffsetY: -panelHeight + dragY,
                exitingStartOffsetY: dragY,
                exitingEndOffsetY: panelHeight,
                duration: defaultDuration
            )
        }
    }
}
