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
    public let animationProfile: PeriodSwipeAnimationProfile

    public init(
        slots: [PeriodConveyorSlotFrame],
        dividerOffsetsY: [CGFloat],
        dividerHeight: CGFloat,
        stripHeight: CGFloat,
        startOriginY: CGFloat,
        slideDeltaY: CGFloat,
        duration: TimeInterval,
        animationProfile: PeriodSwipeAnimationProfile = .baseline()
    ) {
        self.slots = slots
        self.dividerOffsetsY = dividerOffsetsY
        self.dividerHeight = dividerHeight
        self.stripHeight = stripHeight
        self.startOriginY = startOriginY
        self.slideDeltaY = slideDeltaY
        self.duration = duration
        self.animationProfile = animationProfile
    }
}

public struct PeriodBoundaryBounceSpec: Equatable, Sendable {
    public let slots: [PeriodConveyorSlotFrame]
    public let dividerOffsetsY: [CGFloat]
    public let dividerHeight: CGFloat
    public let stripHeight: CGFloat
    public let bounceDeltaY: CGFloat
    public let duration: TimeInterval
    public let animationProfile: PeriodSwipeAnimationProfile

    public init(
        slots: [PeriodConveyorSlotFrame],
        dividerOffsetsY: [CGFloat],
        dividerHeight: CGFloat,
        stripHeight: CGFloat,
        bounceDeltaY: CGFloat,
        duration: TimeInterval,
        animationProfile: PeriodSwipeAnimationProfile = .baseline()
    ) {
        self.slots = slots
        self.dividerOffsetsY = dividerOffsetsY
        self.dividerHeight = dividerHeight
        self.stripHeight = stripHeight
        self.bounceDeltaY = bounceDeltaY
        self.duration = duration
        self.animationProfile = animationProfile
    }
}

public struct PeriodConveyorColumnSlotFrame: Equatable, Sendable {
    public let role: PeriodConveyorSlotRole
    public let frame: CGRect

    public init(role: PeriodConveyorSlotRole, frame: CGRect) {
        self.role = role
        self.frame = frame
    }
}

public struct PeriodConveyorHorizontalDualStripSpec: Equatable, Sendable {
    public let slots: [PeriodConveyorColumnSlotFrame]
    public let dividerFrame: CGRect?
    public let stripSize: CGSize
    public let startOriginY: CGFloat
    public let slideDeltaY: CGFloat
    public let duration: TimeInterval
    public let animationProfile: PeriodSwipeAnimationProfile

    public init(
        slots: [PeriodConveyorColumnSlotFrame],
        dividerFrame: CGRect?,
        stripSize: CGSize,
        startOriginY: CGFloat,
        slideDeltaY: CGFloat,
        duration: TimeInterval,
        animationProfile: PeriodSwipeAnimationProfile = .baseline()
    ) {
        self.slots = slots
        self.dividerFrame = dividerFrame
        self.stripSize = stripSize
        self.startOriginY = startOriginY
        self.slideDeltaY = slideDeltaY
        self.duration = duration
        self.animationProfile = animationProfile
    }
}

public struct PeriodConveyorHorizontalDualBounceSpec: Equatable, Sendable {
    public let slots: [PeriodConveyorColumnSlotFrame]
    public let dividerFrame: CGRect?
    public let stripSize: CGSize
    public let bounceDeltaY: CGFloat
    public let duration: TimeInterval
    public let animationProfile: PeriodSwipeAnimationProfile

    public init(
        slots: [PeriodConveyorColumnSlotFrame],
        dividerFrame: CGRect?,
        stripSize: CGSize,
        bounceDeltaY: CGFloat,
        duration: TimeInterval,
        animationProfile: PeriodSwipeAnimationProfile = .baseline()
    ) {
        self.slots = slots
        self.dividerFrame = dividerFrame
        self.stripSize = stripSize
        self.bounceDeltaY = bounceDeltaY
        self.duration = duration
        self.animationProfile = animationProfile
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
        velocityY: CGFloat = 0,
        animationProfile: PeriodSwipeAnimationProfile? = nil
    ) -> PeriodBoundaryBounceSpec? {
        guard !reduceMotion else { return nil }
        let safeDivider = (dividerHeight.isFinite && dividerHeight >= 0) ? dividerHeight : 0
        let resolvedProfile = animationProfile ?? .baseline(velocityY: velocityY)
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
                duration: resolvedProfile.bounceDuration,
                animationProfile: resolvedProfile
            )
        case .single(let visible):
            let panelHeight: CGFloat
            switch visible {
            case .upper:
                panelHeight = upperHeight
            case .lower:
                panelHeight = lowerHeight
            default:
                panelHeight = max(upperHeight, lowerHeight)
            }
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
                duration: resolvedProfile.bounceDuration,
                animationProfile: resolvedProfile
            )
        case .multiGrid:
            let containerHeight = max(upperHeight, lowerHeight)
            guard containerHeight.isFinite, containerHeight > 0 else { return nil }
            let deltaY = boundaryBounceDistance(
                swipe: swipe,
                velocityY: velocityY,
                containerHeight: containerHeight
            )
            guard deltaY != 0 else { return nil }
            return PeriodBoundaryBounceSpec(
                slots: [
                    PeriodConveyorSlotFrame(role: .currentSingle, y: 0, height: containerHeight)
                ],
                dividerOffsetsY: [],
                dividerHeight: 0,
                stripHeight: containerHeight,
                bounceDeltaY: deltaY,
                duration: resolvedProfile.bounceDuration,
                animationProfile: resolvedProfile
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
        velocityY: CGFloat = 0,
        animationProfile: PeriodSwipeAnimationProfile? = nil
    ) -> PeriodConveyorStripSpec? {
        guard !reduceMotion else { return nil }
        let safeDivider = (dividerHeight.isFinite && dividerHeight > 0) ? dividerHeight : 0
        let resolvedProfile = animationProfile ?? .baseline(velocityY: velocityY)

        switch paneMode {
        case .dual:
            return makeDualStripSpec(
                swipe: swipe,
                upperHeight: upperHeight,
                lowerHeight: lowerHeight,
                dividerHeight: safeDivider,
                animationProfile: resolvedProfile
            )
        case .single(let visible):
            let panelHeight: CGFloat
            switch visible {
            case .upper:
                panelHeight = upperHeight
            case .lower:
                panelHeight = lowerHeight
            default:
                panelHeight = max(upperHeight, lowerHeight)
            }
            return makeSingleStripSpec(
                swipe: swipe,
                panelHeight: panelHeight,
                animationProfile: resolvedProfile
            )
        case .multiGrid:
            return makeSingleStripSpec(
                swipe: swipe,
                panelHeight: max(upperHeight, lowerHeight),
                animationProfile: resolvedProfile
            )
        }
    }

    private static func makeDualStripSpec(
        swipe: SwipeDirection,
        upperHeight: CGFloat,
        lowerHeight: CGFloat,
        dividerHeight: CGFloat,
        animationProfile: PeriodSwipeAnimationProfile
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
                duration: animationProfile.duration,
                animationProfile: animationProfile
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
                duration: animationProfile.duration,
                animationProfile: animationProfile
            )
        }
    }

    private static func makeSingleStripSpec(
        swipe: SwipeDirection,
        panelHeight: CGFloat,
        animationProfile: PeriodSwipeAnimationProfile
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
                duration: animationProfile.duration,
                animationProfile: animationProfile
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
                duration: animationProfile.duration,
                animationProfile: animationProfile
            )
        }
    }

    public static func makeHorizontalDualStripSpec(
        swipe: SwipeDirection,
        leftWidth: CGFloat,
        rightWidth: CGFloat,
        panelHeight: CGFloat,
        dividerWidth: CGFloat,
        reduceMotion: Bool,
        velocityY: CGFloat = 0,
        animationProfile: PeriodSwipeAnimationProfile? = nil
    ) -> PeriodConveyorHorizontalDualStripSpec? {
        guard !reduceMotion,
              leftWidth.isFinite, leftWidth > 0,
              rightWidth.isFinite, rightWidth > 0,
              panelHeight.isFinite, panelHeight > 0 else {
            return nil
        }
        let d = (dividerWidth.isFinite && dividerWidth > 0) ? dividerWidth : 0
        let rightX = leftWidth + d
        let stripWidth = leftWidth + d + rightWidth
        let stripHeight = 2 * panelHeight
        let resolvedProfile = animationProfile ?? .baseline(velocityY: velocityY)
        let dividerFrame: CGRect? = d > 0 ? CGRect(x: leftWidth, y: 0, width: d, height: stripHeight) : nil

        let leftTopRole: PeriodConveyorSlotRole = (swipe == .up) ? .exitingUpper : .newUpper
        let leftBottomRole: PeriodConveyorSlotRole = (swipe == .up) ? .newUpper : .exitingUpper
        let rightTopRole: PeriodConveyorSlotRole = (swipe == .up) ? .exitingLower : .newLower
        let rightBottomRole: PeriodConveyorSlotRole = (swipe == .up) ? .newLower : .exitingLower

        let slots = [
            PeriodConveyorColumnSlotFrame(role: leftTopRole, frame: CGRect(x: 0, y: 0, width: leftWidth, height: panelHeight)),
            PeriodConveyorColumnSlotFrame(role: leftBottomRole, frame: CGRect(x: 0, y: panelHeight, width: leftWidth, height: panelHeight)),
            PeriodConveyorColumnSlotFrame(role: rightTopRole, frame: CGRect(x: rightX, y: 0, width: rightWidth, height: panelHeight)),
            PeriodConveyorColumnSlotFrame(role: rightBottomRole, frame: CGRect(x: rightX, y: panelHeight, width: rightWidth, height: panelHeight))
        ]
        return PeriodConveyorHorizontalDualStripSpec(
            slots: slots,
            dividerFrame: dividerFrame,
            stripSize: CGSize(width: stripWidth, height: stripHeight),
            startOriginY: swipe == .up ? 0 : -panelHeight,
            slideDeltaY: swipe == .up ? -panelHeight : panelHeight,
            duration: resolvedProfile.duration,
            animationProfile: resolvedProfile
        )
    }

    public static func makeHorizontalDualBounceSpec(
        swipe: SwipeDirection,
        leftWidth: CGFloat,
        rightWidth: CGFloat,
        panelHeight: CGFloat,
        dividerWidth: CGFloat,
        reduceMotion: Bool,
        velocityY: CGFloat = 0,
        animationProfile: PeriodSwipeAnimationProfile? = nil
    ) -> PeriodConveyorHorizontalDualBounceSpec? {
        guard !reduceMotion,
              leftWidth.isFinite, leftWidth > 0,
              rightWidth.isFinite, rightWidth > 0,
              panelHeight.isFinite, panelHeight > 0 else {
            return nil
        }
        let d = (dividerWidth.isFinite && dividerWidth > 0) ? dividerWidth : 0
        let deltaY = boundaryBounceDistance(swipe: swipe, velocityY: velocityY, containerHeight: panelHeight)
        guard deltaY != 0 else { return nil }
        let rightX = leftWidth + d
        let stripWidth = leftWidth + d + rightWidth
        let resolvedProfile = animationProfile ?? .baseline(velocityY: velocityY)
        let dividerFrame: CGRect? = d > 0 ? CGRect(x: leftWidth, y: 0, width: d, height: panelHeight) : nil
        return PeriodConveyorHorizontalDualBounceSpec(
            slots: [
                PeriodConveyorColumnSlotFrame(role: .currentUpper, frame: CGRect(x: 0, y: 0, width: leftWidth, height: panelHeight)),
                PeriodConveyorColumnSlotFrame(role: .currentLower, frame: CGRect(x: rightX, y: 0, width: rightWidth, height: panelHeight))
            ],
            dividerFrame: dividerFrame,
            stripSize: CGSize(width: stripWidth, height: panelHeight),
            bounceDeltaY: deltaY,
            duration: resolvedProfile.bounceDuration,
            animationProfile: resolvedProfile
        )
    }
}
