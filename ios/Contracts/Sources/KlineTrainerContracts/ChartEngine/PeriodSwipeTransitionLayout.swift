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
    case currentUpper
    case currentLower
    case currentSingle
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

public struct PeriodBoundaryBounceSpec: Equatable, Sendable {
    public let slots: [PeriodConveyorSlotFrame]
    public let dividerOffsetsY: [CGFloat]
    public let dividerHeight: CGFloat
    public let stripHeight: CGFloat
    public let bounceDeltaY: CGFloat
    public let duration: TimeInterval

    public init(
        slots: [PeriodConveyorSlotFrame],
        dividerOffsetsY: [CGFloat],
        dividerHeight: CGFloat,
        stripHeight: CGFloat,
        bounceDeltaY: CGFloat,
        duration: TimeInterval
    ) {
        self.slots = slots
        self.dividerOffsetsY = dividerOffsetsY
        self.dividerHeight = dividerHeight
        self.stripHeight = stripHeight
        self.bounceDeltaY = bounceDeltaY
        self.duration = duration
    }
}

public struct PeriodTimingControlPoints: Equatable, Sendable {
    public let c1x: Float
    public let c1y: Float
    public let c2x: Float
    public let c2y: Float

    public init(c1x: Float, c1y: Float, c2x: Float, c2y: Float) {
        self.c1x = c1x
        self.c1y = c1y
        self.c2x = c2x
        self.c2y = c2y
    }
}

public enum PeriodSwipeTransitionLayout {
    public static let defaultDuration: TimeInterval = 0.165
    public static let defaultBounceDuration: TimeInterval = 0.24
    public static let minBounceOffset: CGFloat = 14
    public static let maxBounceOffset: CGFloat = 32
    public static let timingControlPoints = PeriodTimingControlPoints(c1x: 0.25, c1y: 0.46, c2x: 0.45, c2y: 0.94)

    public static func transitionDuration(velocityY: CGFloat = 0) -> TimeInterval {
        guard velocityY.isFinite else { return defaultDuration }
        let absV = abs(Double(velocityY))
        guard absV > 800 else { return defaultDuration }
        let velocityBoost = min(0.020, (absV - 800) / 40_000.0)
        return min(0.170, max(0.145, defaultDuration - velocityBoost))
    }

    public static func boundaryBounceDistance(
        swipe: SwipeDirection,
        velocityY: CGFloat = 0,
        containerHeight: CGFloat
    ) -> CGFloat {
        guard containerHeight.isFinite, containerHeight > 0 else { return 0 }
        let safeVelocity = velocityY.isFinite ? abs(velocityY) : 0
        let t = min(1, max(0, (safeVelocity - 300) / 1_400))
        let preferred = minBounceOffset + t * (maxBounceOffset - minBounceOffset)
        let capped = min(preferred, containerHeight * 0.25)
        guard capped > 0 else { return 0 }
        return swipe == .up ? -capped : capped
    }

    public static func makeBoundaryBounceSpec(
        paneMode: PaneDisplayMode,
        swipe: SwipeDirection,
        upperHeight: CGFloat,
        lowerHeight: CGFloat,
        dividerHeight: CGFloat,
        reduceMotion: Bool,
        velocityY: CGFloat = 0
    ) -> PeriodBoundaryBounceSpec? {
        guard !reduceMotion else { return nil }
        let safeDivider = (dividerHeight.isFinite && dividerHeight >= 0) ? dividerHeight : 0
        switch paneMode {
        case .dual:
            guard upperHeight.isFinite, upperHeight > 0, lowerHeight.isFinite, lowerHeight > 0 else {
                return nil
            }
            let stripHeight = upperHeight + safeDivider + lowerHeight
            let deltaY = boundaryBounceDistance(
                swipe: swipe,
                velocityY: velocityY,
                containerHeight: stripHeight
            )
            guard deltaY != 0 else { return nil }
            return PeriodBoundaryBounceSpec(
                slots: [
                    PeriodConveyorSlotFrame(role: .currentUpper, y: 0, height: upperHeight),
                    PeriodConveyorSlotFrame(role: .currentLower, y: upperHeight + safeDivider, height: lowerHeight)
                ],
                dividerOffsetsY: safeDivider > 0 ? [upperHeight] : [],
                dividerHeight: safeDivider,
                stripHeight: stripHeight,
                bounceDeltaY: deltaY,
                duration: defaultBounceDuration
            )
        case .single(let visible):
            let panelHeight = (visible == .upper) ? upperHeight : lowerHeight
            guard panelHeight.isFinite, panelHeight > 0 else { return nil }
            let deltaY = boundaryBounceDistance(
                swipe: swipe,
                velocityY: velocityY,
                containerHeight: panelHeight
            )
            guard deltaY != 0 else { return nil }
            return PeriodBoundaryBounceSpec(
                slots: [
                    PeriodConveyorSlotFrame(role: .currentSingle, y: 0, height: panelHeight)
                ],
                dividerOffsetsY: [],
                dividerHeight: 0,
                stripHeight: panelHeight,
                bounceDeltaY: deltaY,
                duration: defaultBounceDuration
            )
        }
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

        switch paneMode {
        case .dual:
            return makeDualStripSpec(
                swipe: swipe,
                upperHeight: upperHeight,
                lowerHeight: lowerHeight,
                dividerHeight: safeDivider,
                duration: duration
            )
        case .single(let visible):
            let panelHeight = (visible == .upper) ? upperHeight : lowerHeight
            return makeSingleStripSpec(swipe: swipe, panelHeight: panelHeight, duration: duration)
        }
    }

    private static func makeDualStripSpec(
        swipe: SwipeDirection,
        upperHeight: CGFloat,
        lowerHeight: CGFloat,
        dividerHeight: CGFloat,
        duration: TimeInterval
    ) -> PeriodConveyorStripSpec? {
        guard upperHeight.isFinite, upperHeight > 0, lowerHeight.isFinite, lowerHeight > 0 else {
            return nil
        }
        let d = dividerHeight
        switch swipe {
        case .up:
            return PeriodConveyorStripSpec(
                slots: [
                    PeriodConveyorSlotFrame(role: .exitingUpper, y: 0, height: upperHeight),
                    PeriodConveyorSlotFrame(role: .newUpper, y: upperHeight + d, height: upperHeight),
                    PeriodConveyorSlotFrame(role: .newLower, y: 2 * upperHeight + 2 * d, height: lowerHeight)
                ],
                dividerOffsetsY: [upperHeight, 2 * upperHeight + d],
                dividerHeight: d,
                stripHeight: 2 * upperHeight + lowerHeight + 2 * d,
                startOriginY: 0,
                slideDeltaY: -(upperHeight + d),
                duration: duration
            )
        case .down:
            return PeriodConveyorStripSpec(
                slots: [
                    PeriodConveyorSlotFrame(role: .newUpper, y: 0, height: upperHeight),
                    PeriodConveyorSlotFrame(role: .newLower, y: upperHeight + d, height: lowerHeight),
                    PeriodConveyorSlotFrame(role: .exitingLower, y: upperHeight + lowerHeight + 2 * d, height: lowerHeight)
                ],
                dividerOffsetsY: [upperHeight, upperHeight + lowerHeight + d],
                dividerHeight: d,
                stripHeight: upperHeight + 2 * lowerHeight + 2 * d,
                startOriginY: -(upperHeight + d),
                slideDeltaY: upperHeight + d,
                duration: duration
            )
        }
    }

    private static func makeSingleStripSpec(
        swipe: SwipeDirection,
        panelHeight: CGFloat,
        duration: TimeInterval
    ) -> PeriodConveyorStripSpec? {
        guard panelHeight.isFinite, panelHeight > 0 else { return nil }
        switch swipe {
        case .up:
            return PeriodConveyorStripSpec(
                slots: [
                    PeriodConveyorSlotFrame(role: .exitingSingle, y: 0, height: panelHeight),
                    PeriodConveyorSlotFrame(role: .newSingle, y: panelHeight, height: panelHeight)
                ],
                dividerOffsetsY: [],
                dividerHeight: 0,
                stripHeight: 2 * panelHeight,
                startOriginY: 0,
                slideDeltaY: -panelHeight,
                duration: duration
            )
        case .down:
            return PeriodConveyorStripSpec(
                slots: [
                    PeriodConveyorSlotFrame(role: .newSingle, y: 0, height: panelHeight),
                    PeriodConveyorSlotFrame(role: .exitingSingle, y: panelHeight, height: panelHeight)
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
