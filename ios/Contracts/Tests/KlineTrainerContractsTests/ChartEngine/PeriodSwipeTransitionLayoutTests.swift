// ios/Contracts/Tests/KlineTrainerContractsTests/ChartEngine/PeriodSwipeTransitionLayoutTests.swift
// B2.6.1 §1.4: 多周期竖滑跟手阻尼与双向传送带位移动画纯函数单测

import CoreGraphics
import Testing
@testable import KlineTrainerContracts

@Suite("B2.6.1 PeriodSwipeTransitionLayoutTests")
struct PeriodSwipeTransitionLayoutTests {

    @Test("dampedDragOffset handles invalid inputs and zero translation")
    func dampedDragInvalidAndZero() {
        #expect(PeriodSwipeTransitionLayout.dampedDragOffset(rawTranslationY: 0, canSwitchInDirection: true, panelHeight: 300) == 0)
        #expect(PeriodSwipeTransitionLayout.dampedDragOffset(rawTranslationY: -40, canSwitchInDirection: true, panelHeight: 0) == 0)
        #expect(PeriodSwipeTransitionLayout.dampedDragOffset(rawTranslationY: -40, canSwitchInDirection: true, panelHeight: -100) == 0)
        #expect(PeriodSwipeTransitionLayout.dampedDragOffset(rawTranslationY: .nan, canSwitchInDirection: true, panelHeight: 300) == 0)
        #expect(PeriodSwipeTransitionLayout.dampedDragOffset(rawTranslationY: .infinity, canSwitchInDirection: true, panelHeight: 300) == 0)
        #expect(PeriodSwipeTransitionLayout.dampedDragOffset(rawTranslationY: -40, canSwitchInDirection: true, panelHeight: .nan) == 0)
    }

    @Test("dampedDragOffset tracks 1:1 within 0.85 * panelHeight when switchable, soft-caps < panelHeight, and rubber-bands at boundary")
    func dampedDragSymmetryAndCaps() {
        let h: CGFloat = 300
        let upLinear = PeriodSwipeTransitionLayout.dampedDragOffset(rawTranslationY: -120, canSwitchInDirection: true, panelHeight: h)
        let downLinear = PeriodSwipeTransitionLayout.dampedDragOffset(rawTranslationY: 120, canSwitchInDirection: true, panelHeight: h)
        let upBoundary = PeriodSwipeTransitionLayout.dampedDragOffset(rawTranslationY: -120, canSwitchInDirection: false, panelHeight: h)
        let extremeSwitchable = PeriodSwipeTransitionLayout.dampedDragOffset(rawTranslationY: -10_000, canSwitchInDirection: true, panelHeight: h)
        let extremeBoundary = PeriodSwipeTransitionLayout.dampedDragOffset(rawTranslationY: 10_000, canSwitchInDirection: false, panelHeight: h)

        #expect(abs(upLinear - (-120)) < 1e-6)
        #expect(abs(downLinear - 120) < 1e-6)
        #expect(abs(upLinear + downLinear) < 1e-6)
        #expect(abs(upBoundary) < abs(upLinear))
        #expect(abs(extremeSwitchable) <= h + 1e-6)
        #expect(abs(extremeSwitchable) >= h * 0.99)
        #expect(abs(extremeBoundary) <= h * 0.18 + 1e-6)
    }

    @Test("settleDuration and incomingBaseOffsetY compute smooth Wenhua conveyor geometry")
    func settleDurationAndIncomingBaseOffset() {
        let dFull = PeriodSwipeTransitionLayout.settleDuration(remainingDistance: 300, stride: 300, velocityY: 0)
        let dHalf = PeriodSwipeTransitionLayout.settleDuration(remainingDistance: 150, stride: 300, velocityY: 0)
        let dFlick = PeriodSwipeTransitionLayout.settleDuration(remainingDistance: 280, stride: 300, velocityY: -1200)

        #expect(dFull >= 0.15 && dFull <= 0.24)
        #expect(dHalf < dFull)
        #expect(dFlick < dFull)
        #expect(dFlick >= 0.15)

        #expect(PeriodSwipeTransitionLayout.incomingBaseOffsetY(paneMode: .dual, direction: .toLarger, panelHeight: 0, dividerHeight: 1) == nil)
        #expect(PeriodSwipeTransitionLayout.incomingBaseOffsetY(paneMode: .dual, direction: .toLarger, panelHeight: 300, dividerHeight: 1) == 602)
        #expect(PeriodSwipeTransitionLayout.incomingBaseOffsetY(paneMode: .dual, direction: .toSmaller, panelHeight: 300, dividerHeight: 1) == -301)
        #expect(PeriodSwipeTransitionLayout.incomingBaseOffsetY(paneMode: .single(.upper), direction: .toLarger, panelHeight: 500, dividerHeight: 1) == 500)
        #expect(PeriodSwipeTransitionLayout.incomingBaseOffsetY(paneMode: .single(.upper), direction: .toSmaller, panelHeight: 500, dividerHeight: 1) == -500)
    }

    @Test("makeTransitionPlan returns nil for Reduce Motion or invalid height")
    func transitionPlanGuards() {
        #expect(PeriodSwipeTransitionLayout.makeTransitionPlan(
            paneMode: .dual, swipe: .up, currentDragOffsetY: -18,
            panelHeight: 280, dividerHeight: 1, reduceMotion: true
        ) == nil)
        #expect(PeriodSwipeTransitionLayout.makeTransitionPlan(
            paneMode: .dual, swipe: .up, currentDragOffsetY: -18,
            panelHeight: 0, dividerHeight: 1, reduceMotion: false
        ) == nil)
        #expect(PeriodSwipeTransitionLayout.makeTransitionPlan(
            paneMode: .single(.upper), swipe: .down, currentDragOffsetY: 12,
            panelHeight: .nan, dividerHeight: 1, reduceMotion: false
        ) == nil)
    }

    @Test("makeTransitionPlan dual up and down satisfy rigid-body conveyor invariant")
    func transitionPlanDualMode() {
        let h: CGFloat = 300
        let d: CGFloat = 1
        let stride = h + d

        let upDrag: CGFloat = -24
        let up = PeriodSwipeTransitionLayout.makeTransitionPlan(
            paneMode: .dual, swipe: .up, currentDragOffsetY: upDrag,
            panelHeight: h, dividerHeight: d, reduceMotion: false
        )
        #expect(up != nil)
        if let up {
            #expect(up.exitingPanel == .upper)
            #expect(abs(up.liveStartOffsetY - (stride + upDrag)) < 1e-6)
            #expect(abs(up.exitingStartOffsetY - upDrag) < 1e-6)
            #expect(abs(up.exitingEndOffsetY - (-stride)) < 1e-6)
            #expect(up.duration >= 0.15 && up.duration <= 0.24)
            let liveTravel = 0 - up.liveStartOffsetY
            let exitingTravel = up.exitingEndOffsetY - up.exitingStartOffsetY
            #expect(abs(liveTravel - exitingTravel) < 1e-6)
        }

        let downDrag: CGFloat = 20
        let down = PeriodSwipeTransitionLayout.makeTransitionPlan(
            paneMode: .dual, swipe: .down, currentDragOffsetY: downDrag,
            panelHeight: h, dividerHeight: d, reduceMotion: false
        )
        #expect(down != nil)
        if let down {
            #expect(down.exitingPanel == .lower)
            #expect(abs(down.liveStartOffsetY - (-stride + downDrag)) < 1e-6)
            #expect(abs(down.exitingStartOffsetY - (stride + downDrag)) < 1e-6)
            #expect(abs(down.exitingEndOffsetY - (2 * stride)) < 1e-6)
            #expect(down.duration >= 0.15 && down.duration <= 0.24)
            let liveTravel = 0 - down.liveStartOffsetY
            let exitingTravel = down.exitingEndOffsetY - down.exitingStartOffsetY
            #expect(abs(liveTravel - exitingTravel) < 1e-6)
        }
    }

    @Test("makeTransitionPlan single pane upper and lower satisfy rigid-body conveyor invariant")
    func transitionPlanSingleMode() {
        let h: CGFloat = 500
        let upSingle = PeriodSwipeTransitionLayout.makeTransitionPlan(
            paneMode: .single(.lower), swipe: .up, currentDragOffsetY: -30,
            panelHeight: h, dividerHeight: 1, reduceMotion: false
        )
        #expect(upSingle?.exitingPanel == .lower)
        #expect(upSingle?.liveStartOffsetY == h - 30)
        #expect(upSingle?.exitingStartOffsetY == -30)
        #expect(upSingle?.exitingEndOffsetY == -h)

        let downSingle = PeriodSwipeTransitionLayout.makeTransitionPlan(
            paneMode: .single(.upper), swipe: .down, currentDragOffsetY: 18,
            panelHeight: h, dividerHeight: 1, reduceMotion: false
        )
        #expect(downSingle?.exitingPanel == .upper)
        #expect(downSingle?.liveStartOffsetY == -h + 18)
        #expect(downSingle?.exitingStartOffsetY == 18)
        #expect(downSingle?.exitingEndOffsetY == h)
    }
}
