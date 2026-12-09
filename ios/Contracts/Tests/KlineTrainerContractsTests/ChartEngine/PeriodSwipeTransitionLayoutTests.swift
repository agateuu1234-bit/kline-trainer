// ios/Contracts/Tests/KlineTrainerContractsTests/ChartEngine/PeriodSwipeTransitionLayoutTests.swift
// B2.6.1 §1.4: 多周期竖滑刚体传送带布局与文华缓动时序纯函数单测

import CoreGraphics
import Testing
@testable import KlineTrainerContracts

@Suite("B2.6.1 PeriodSwipeTransitionLayoutTests")
struct PeriodSwipeTransitionLayoutTests {

    @Test("transitionDuration and timingControlPoints match Wenhua crisp quadratic ease-out curve")
    func transitionDurationAndTimingCurve() {
        #expect(abs(PeriodSwipeTransitionLayout.defaultDuration - 0.165) < 1e-6)
        let cp = PeriodSwipeTransitionLayout.timingControlPoints
        #expect(cp.c1x == Float(0.25))
        #expect(cp.c1y == Float(0.46))
        #expect(cp.c2x == Float(0.45))
        #expect(cp.c2y == Float(0.94))

        let normal = PeriodSwipeTransitionLayout.transitionDuration(velocityY: -300)
        let threshold = PeriodSwipeTransitionLayout.transitionDuration(velocityY: -800)
        let fast = PeriodSwipeTransitionLayout.transitionDuration(velocityY: -1200)
        let ultraFast = PeriodSwipeTransitionLayout.transitionDuration(velocityY: -3000)
        let invalidNan = PeriodSwipeTransitionLayout.transitionDuration(velocityY: .nan)
        let invalidInf = PeriodSwipeTransitionLayout.transitionDuration(velocityY: .infinity)

        #expect(abs(normal - 0.165) < 1e-6)
        #expect(abs(threshold - 0.165) < 1e-6)
        #expect(fast < normal && fast >= 0.145 && fast <= 0.170)
        #expect(abs(ultraFast - 0.145) < 1e-6)
        #expect(abs(invalidNan - 0.165) < 1e-6)
        #expect(abs(invalidInf - 0.165) < 1e-6)
    }

    @Test("makeStripSpec returns nil for Reduce Motion or invalid panel heights")
    func makeStripSpecGuards() {
        #expect(PeriodSwipeTransitionLayout.makeStripSpec(
            paneMode: .dual, swipe: .up, upperHeight: 280, lowerHeight: 280,
            dividerHeight: 1, reduceMotion: true
        ) == nil)
        #expect(PeriodSwipeTransitionLayout.makeStripSpec(
            paneMode: .dual, swipe: .up, upperHeight: 0, lowerHeight: 280,
            dividerHeight: 1, reduceMotion: false
        ) == nil)
        #expect(PeriodSwipeTransitionLayout.makeStripSpec(
            paneMode: .dual, swipe: .down, upperHeight: 280, lowerHeight: -10,
            dividerHeight: 1, reduceMotion: false
        ) == nil)
        #expect(PeriodSwipeTransitionLayout.makeStripSpec(
            paneMode: .single(.upper), swipe: .up, upperHeight: .nan, lowerHeight: 500,
            dividerHeight: 0, reduceMotion: false
        ) == nil)
        #expect(PeriodSwipeTransitionLayout.makeStripSpec(
            paneMode: .single(.lower), swipe: .down, upperHeight: 500, lowerHeight: 0,
            dividerHeight: 0, reduceMotion: false
        ) == nil)
    }

    @Test("makeStripSpec dual mode computes rigid 3-slot conveyor and exact post-slide alignment including asymmetric odd-pixel panels")
    func makeStripSpecDualMode() {
        let upperH: CGFloat = 299.5
        let lowerH: CGFloat = 300.0
        let d: CGFloat = 0.5

        let up = PeriodSwipeTransitionLayout.makeStripSpec(
            paneMode: .dual, swipe: .up,
            upperHeight: upperH, lowerHeight: lowerH, dividerHeight: d,
            reduceMotion: false, velocityY: -600
        )
        #expect(up != nil)
        if let up {
            #expect(up.slots.map(\.role) == [.exitingUpper, .newUpper, .newLower])
            #expect(abs(up.stripHeight - (2 * upperH + lowerH + 2 * d)) < 1e-6)
            #expect(abs(up.startOriginY - 0) < 1e-6)
            #expect(abs(up.slideDeltaY - (-(upperH + d))) < 1e-6)
            #expect(up.dividerOffsetsY == [upperH, 2 * upperH + d])
            let finalOrigin = up.startOriginY + up.slideDeltaY
            let newUpperSlot = up.slots[1]
            let newLowerSlot = up.slots[2]
            #expect(abs(finalOrigin + newUpperSlot.y - 0) < 1e-6)
            #expect(abs(finalOrigin + newLowerSlot.y - (upperH + d)) < 1e-6)
        }

        let down = PeriodSwipeTransitionLayout.makeStripSpec(
            paneMode: .dual, swipe: .down,
            upperHeight: upperH, lowerHeight: lowerH, dividerHeight: d,
            reduceMotion: false, velocityY: 1200
        )
        #expect(down != nil)
        if let down {
            #expect(down.slots.map(\.role) == [.newUpper, .newLower, .exitingLower])
            #expect(abs(down.stripHeight - (upperH + 2 * lowerH + 2 * d)) < 1e-6)
            #expect(abs(down.startOriginY - (-(upperH + d))) < 1e-6)
            #expect(abs(down.slideDeltaY - (upperH + d)) < 1e-6)
            #expect(down.dividerOffsetsY == [upperH, upperH + lowerH + d])
            #expect(down.duration < PeriodSwipeTransitionLayout.defaultDuration)
            let finalOrigin = down.startOriginY + down.slideDeltaY
            let newUpperSlot = down.slots[0]
            let newLowerSlot = down.slots[1]
            #expect(abs(finalOrigin + newUpperSlot.y - 0) < 1e-6)
            #expect(abs(finalOrigin + newLowerSlot.y - (upperH + d)) < 1e-6)
        }
    }

    @Test("makeStripSpec single pane upper and lower satisfy rigid 2-slot conveyor invariant")
    func makeStripSpecSingleMode() {
        let upSingle = PeriodSwipeTransitionLayout.makeStripSpec(
            paneMode: .single(.lower), swipe: .up,
            upperHeight: 0, lowerHeight: 540, dividerHeight: 1, reduceMotion: false
        )
        #expect(upSingle != nil)
        if let upSingle {
            #expect(upSingle.slots.map(\.role) == [.exitingSingle, .newSingle])
            #expect(upSingle.dividerOffsetsY.isEmpty)
            #expect(upSingle.stripHeight == 1080)
            #expect(upSingle.startOriginY == 0)
            #expect(upSingle.slideDeltaY == -540)
            #expect(upSingle.startOriginY + upSingle.slideDeltaY + upSingle.slots[1].y == 0)
        }

        let downSingle = PeriodSwipeTransitionLayout.makeStripSpec(
            paneMode: .single(.upper), swipe: .down,
            upperHeight: 520, lowerHeight: 0, dividerHeight: 1, reduceMotion: false
        )
        #expect(downSingle != nil)
        if let downSingle {
            #expect(downSingle.slots.map(\.role) == [.newSingle, .exitingSingle])
            #expect(downSingle.dividerOffsetsY.isEmpty)
            #expect(downSingle.stripHeight == 1040)
            #expect(downSingle.startOriginY == -520)
            #expect(downSingle.slideDeltaY == 520)
            #expect(downSingle.startOriginY + downSingle.slideDeltaY + downSingle.slots[0].y == 0)
        }
    }
}
