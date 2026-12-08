// ios/Contracts/Sources/KlineTrainerContracts/ChartEngine/PeriodSwipeTransitionLayout.swift
// B2.6.1 §1.4: 多周期竖滑刚体传送带几何布局与缓动时序纯函数（复刻文华财经 150-165ms GPU 合成滑轨）

import CoreGraphics
import Foundation

public enum PeriodConveyorSlotRole: Equatable, Sendable {
    case exitingUpper
    case exitingLower
    case exitingSingle
    case newUpper
    case newLower
    case newSingle
}

public struct PeriodConveyorSlotFrame: Equatable, Sendable {
    public let role: PeriodConveyorSlotRole
    public let y: CGFloat
    public let height: CGFloat

    public init(role: PeriodConveyorSlotRole, y: CGFloat, height: CGFloat) {
        self.role = role
        self.y = y
        self.height = height
    }
}

public struct PeriodConveyorStripSpec: Equatable, Sendable {
    public let slots: [PeriodConveyorSlotFrame]
    public let dividerOffsetsY: [CGFloat]
    public let dividerHeight: CGFloat
    public let stripHeight: CGFloat
    public let startOriginY: CGFloat
    public let slideDeltaY: CGFloat
    public let duration: TimeInterval

    public init(
        slots: [PeriodConveyorSlotFrame],
        dividerOffsetsY: [CGFloat],
        dividerHeight: CGFloat,
        stripHeight: CGFloat,
        startOriginY: CGFloat,
        slideDeltaY: CGFloat,
        duration: TimeInterval
    ) {
        self.slots = slots
        self.dividerOffsetsY = dividerOffsetsY
        self.dividerHeight = dividerHeight
        self.stripHeight = stripHeight
        self.startOriginY = startOriginY
        self.slideDeltaY = slideDeltaY
        self.duration = duration
    }
}

public enum PeriodSwipeTransitionLayout {
    public static let defaultDuration: TimeInterval = 0.165
    public static let timingControlPoints: (c1x: Float, c1y: Float, c2x: Float, c2y: Float) = (0.25, 0.46, 0.45, 0.94)

    public static func transitionDuration(velocityY: CGFloat = 0) -> TimeInterval {
        guard velocityY.isFinite else { return defaultDuration }
        let absV = abs(Double(velocityY))
        guard absV > 800 else { return defaultDuration }
        let velocityBoost = min(0.020, (absV - 800) / 40_000.0)
        return min(0.170, max(0.145, defaultDuration - velocityBoost))
    }

    public static func makeStripSpec(
        paneMode: PaneDisplayMode,
        swipe: SwipeDirection,
        upperHeight: CGFloat,
        lowerHeight: CGFloat,
        dividerHeight: CGFloat,
        reduceMotion: Bool,
        velocityY: CGFloat = 0
    ) -> PeriodConveyorStripSpec? {
        guard !reduceMotion else { return nil }
        let safeDivider = (dividerHeight.isFinite && dividerHeight > 0) ? dividerHeight : 0
        let duration = transitionDuration(velocityY: velocityY)

        switch (paneMode, swipe) {
        case (.dual, .up):
            guard upperHeight.isFinite, upperHeight > 0, lowerHeight.isFinite, lowerHeight > 0 else {
                return nil
            }
            let d = safeDivider
            return PeriodConveyorStripSpec(
                slots: [
                    PeriodConveyorSlotFrame(role: .exitingUpper, y: 0, height: upperHeight),
                    PeriodConveyorSlotFrame(role: .newUpper, y: upperHeight + d, height: upperHeight),
                    PeriodConveyorSlotFrame(role: .newLower, y: 2 * upperHeight + 2 * d, height: lowerHeight),
                ],
                dividerOffsetsY: [upperHeight, 2 * upperHeight + d],
                dividerHeight: d,
                stripHeight: 2 * upperHeight + lowerHeight + 2 * d,
                startOriginY: 0,
                slideDeltaY: -(upperHeight + d),
                duration: duration
            )

        case (.dual, .down):
            guard upperHeight.isFinite, upperHeight > 0, lowerHeight.isFinite, lowerHeight > 0 else {
                return nil
            }
            let d = safeDivider
            return PeriodConveyorStripSpec(
                slots: [
                    PeriodConveyorSlotFrame(role: .newUpper, y: 0, height: upperHeight),
                    PeriodConveyorSlotFrame(role: .newLower, y: upperHeight + d, height: lowerHeight),
                    PeriodConveyorSlotFrame(role: .exitingLower, y: upperHeight + lowerHeight + 2 * d, height: lowerHeight),
                ],
                dividerOffsetsY: [upperHeight, upperHeight + lowerHeight + d],
                dividerHeight: d,
                stripHeight: upperHeight + 2 * lowerHeight + 2 * d,
                startOriginY: -(upperHeight + d),
                slideDeltaY: upperHeight + d,
                duration: duration
            )

        case (.single(let visible), .up):
            let panelHeight = (visible == .upper) ? upperHeight : lowerHeight
            guard panelHeight.isFinite, panelHeight > 0 else { return nil }
            return PeriodConveyorStripSpec(
                slots: [
                    PeriodConveyorSlotFrame(role: .exitingSingle, y: 0, height: panelHeight),
                    PeriodConveyorSlotFrame(role: .newSingle, y: panelHeight, height: panelHeight),
                ],
                dividerOffsetsY: [],
                dividerHeight: 0,
                stripHeight: 2 * panelHeight,
                startOriginY: 0,
                slideDeltaY: -panelHeight,
                duration: duration
            )

        case (.single(let visible), .down):
            let panelHeight = (visible == .upper) ? upperHeight : lowerHeight
            guard panelHeight.isFinite, panelHeight > 0 else { return nil }
            return PeriodConveyorStripSpec(
                slots: [
                    PeriodConveyorSlotFrame(role: .newSingle, y: 0, height: panelHeight),
                    PeriodConveyorSlotFrame(role: .exitingSingle, y: panelHeight, height: panelHeight),
                ],
                dividerOffsetsY: [],
                dividerHeight: 0,
                stripHeight: 2 * panelHeight,
                startOriginY: -panelHeight,
                slideDeltaY: panelHeight,
                duration: duration
            )
        }
    }
}
