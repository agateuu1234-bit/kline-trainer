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

    @Test("dampedDragOffset preserves direction, respects switchable vs boundary caps, and is symmetric")
    func dampedDragSymmetryAndCaps() {
        let h: CGFloat = 300
        let upSwitchable = PeriodSwipeTransitionLayout.dampedDragOffset(rawTranslationY: -120, canSwitchInDirection: true, panelHeight: h)
        let downSwitchable = PeriodSwipeTransitionLayout.dampedDragOffset(rawTranslationY: 120, canSwitchInDirection: true, panelHeight: h)
        let upBoundary = PeriodSwipeTransitionLayout.dampedDragOffset(rawTranslationY: -120, canSwitchInDirection: false, panelHeight: h)
        let extremeSwitchable = PeriodSwipeTransitionLayout.dampedDragOffset(rawTranslationY: -10_000, canSwitchInDirection: true, panelHeight: h)
        let extremeBoundary = PeriodSwipeTransitionLayout.dampedDragOffset(rawTranslationY: 10_000, canSwitchInDirection: false, panelHeight: h)

        #expect(upSwitchable < 0)
        #expect(abs(upSwitchable + downSwitchable) < 1e-6)
        #expect(abs(upBoundary) < abs(upSwitchable))
        #expect(abs(extremeSwitchable) <= h * 0.32 + 1e-6)
        #expect(abs(extremeBoundary) <= h * 0.14 + 1e-6)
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
            #expect(up.duration == 0.26)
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
            #expect(down.duration == 0.26)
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
