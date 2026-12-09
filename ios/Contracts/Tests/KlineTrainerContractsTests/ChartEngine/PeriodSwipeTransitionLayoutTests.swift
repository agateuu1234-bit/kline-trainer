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

    @Test("boundaryBounceDistance produces clamped signed bounce distance respecting height and velocity")
    func boundaryBounceDistanceSizingAndSign() {
        let lowUp = PeriodSwipeTransitionLayout.boundaryBounceDistance(
            swipe: .up, velocityY: -100, containerHeight: 600
        )
        let highUp = PeriodSwipeTransitionLayout.boundaryBounceDistance(
            swipe: .up, velocityY: -2200, containerHeight: 600
        )
        #expect(lowUp < 0)
        #expect(abs(lowUp) >= PeriodSwipeTransitionLayout.minBounceOffset)
        #expect(abs(highUp) <= PeriodSwipeTransitionLayout.maxBounceOffset)
        #expect(abs(highUp) >= abs(lowUp))

        let down = PeriodSwipeTransitionLayout.boundaryBounceDistance(
            swipe: .down, velocityY: 900, containerHeight: 600
        )
        #expect(down > 0)
        #expect(down >= PeriodSwipeTransitionLayout.minBounceOffset)
        #expect(down <= PeriodSwipeTransitionLayout.maxBounceOffset)

        let compact = PeriodSwipeTransitionLayout.boundaryBounceDistance(
            swipe: .down, velocityY: 2000, containerHeight: 40
        )
        #expect(compact > 0 && compact <= 40 * 0.25)

        #expect(PeriodSwipeTransitionLayout.boundaryBounceDistance(swipe: .up, velocityY: 0, containerHeight: 0) == 0)
        #expect(PeriodSwipeTransitionLayout.boundaryBounceDistance(swipe: .up, velocityY: .nan, containerHeight: 300) < 0)
    }

    @Test("makeBoundaryBounceSpec supports dual and single modes and guards ReduceMotion or invalid bounds")
    func makeBoundaryBounceSpecDualSingleAndGuards() {
        let dualUp = PeriodSwipeTransitionLayout.makeBoundaryBounceSpec(
            paneMode: .dual, swipe: .up,
            upperHeight: 299.5, lowerHeight: 300.0, dividerHeight: 0.5,
            reduceMotion: false, velocityY: -900
        )
        #expect(dualUp != nil)
        if let dualUp {
            #expect(dualUp.slots.map(\.role) == [.currentUpper, .currentLower])
            #expect(dualUp.slots[0].y == 0)
            #expect(dualUp.slots[0].height == 299.5)
            #expect(dualUp.slots[1].y == 300.0)
            #expect(dualUp.slots[1].height == 300.0)
            #expect(dualUp.dividerOffsetsY == [299.5])
            #expect(dualUp.stripHeight == 600.0)
            #expect(dualUp.bounceDeltaY < 0)
            #expect(dualUp.duration == PeriodSwipeTransitionLayout.defaultBounceDuration)
        }

        let singleDown = PeriodSwipeTransitionLayout.makeBoundaryBounceSpec(
            paneMode: .single(.lower), swipe: .down,
            upperHeight: 0, lowerHeight: 540, dividerHeight: 1,
            reduceMotion: false, velocityY: 600
        )
        #expect(singleDown != nil)
        if let singleDown {
            #expect(singleDown.slots.map(\.role) == [.currentSingle])
            #expect(singleDown.slots[0].y == 0)
            #expect(singleDown.slots[0].height == 540)
            #expect(singleDown.dividerOffsetsY.isEmpty)
            #expect(singleDown.dividerHeight == 0)
            #expect(singleDown.stripHeight == 540)
            #expect(singleDown.bounceDeltaY > 0)
        }

        #expect(PeriodSwipeTransitionLayout.makeBoundaryBounceSpec(
            paneMode: .dual, swipe: .up,
            upperHeight: 300, lowerHeight: 300, dividerHeight: 0.5,
            reduceMotion: true, velocityY: -900
        ) == nil)
        #expect(PeriodSwipeTransitionLayout.makeBoundaryBounceSpec(
            paneMode: .dual, swipe: .up,
            upperHeight: 0, lowerHeight: 300, dividerHeight: 0.5,
            reduceMotion: false, velocityY: -900
        ) == nil)
        #expect(PeriodSwipeTransitionLayout.makeBoundaryBounceSpec(
            paneMode: .single(.upper), swipe: .down,
            upperHeight: 0, lowerHeight: 500, dividerHeight: 0.5,
            reduceMotion: false, velocityY: 900
        ) == nil)
    }

    @Test("makeHorizontalDualStripSpec computes 2-column rigid conveyor, vertical divider, and guards reduceMotion")
    func makeHorizontalDualStripSpecTests() {
        #expect(PeriodSwipeTransitionLayout.makeHorizontalDualStripSpec(
            swipe: .up, leftWidth: 366, rightWidth: 367, panelHeight: 280,
            dividerWidth: 1, reduceMotion: true
        ) == nil)
        #expect(PeriodSwipeTransitionLayout.makeHorizontalDualStripSpec(
            swipe: .up, leftWidth: 0, rightWidth: 367, panelHeight: 280,
            dividerWidth: 1, reduceMotion: false
        ) == nil)

        let up = PeriodSwipeTransitionLayout.makeHorizontalDualStripSpec(
            swipe: .up, leftWidth: 366, rightWidth: 367, panelHeight: 280,
            dividerWidth: 1, reduceMotion: false, velocityY: -600
        )
        #expect(up != nil)
        if let up {
            #expect(up.slots.map(\.role) == [.exitingUpper, .newUpper, .exitingLower, .newLower])
            #expect(up.slots[0].frame == CGRect(x: 0, y: 0, width: 366, height: 280))
            #expect(up.slots[1].frame == CGRect(x: 0, y: 280, width: 366, height: 280))
            #expect(up.slots[2].frame == CGRect(x: 367, y: 0, width: 367, height: 280))
            #expect(up.slots[3].frame == CGRect(x: 367, y: 280, width: 367, height: 280))
            #expect(up.dividerFrame == CGRect(x: 366, y: 0, width: 1, height: 560))
            #expect(up.stripSize == CGSize(width: 734, height: 560))
            #expect(up.startOriginY == 0)
            #expect(up.slideDeltaY == -280)
        }

        let down = PeriodSwipeTransitionLayout.makeHorizontalDualStripSpec(
            swipe: .down, leftWidth: 366, rightWidth: 367, panelHeight: 280,
            dividerWidth: 1, reduceMotion: false, velocityY: 900
        )
        #expect(down != nil)
        if let down {
            #expect(down.slots.map(\.role) == [.newUpper, .exitingUpper, .newLower, .exitingLower])
            #expect(down.slots[0].frame == CGRect(x: 0, y: 0, width: 366, height: 280))
            #expect(down.slots[1].frame == CGRect(x: 0, y: 280, width: 366, height: 280))
            #expect(down.slots[2].frame == CGRect(x: 367, y: 0, width: 367, height: 280))
            #expect(down.slots[3].frame == CGRect(x: 367, y: 280, width: 367, height: 280))
            #expect(down.startOriginY == -280)
            #expect(down.slideDeltaY == 280)
        }
    }

    @Test("makeHorizontalDualBounceSpec computes side-by-side boundary bounce with vertical divider")
    func makeHorizontalDualBounceSpecTests() {
        let bounceUp = PeriodSwipeTransitionLayout.makeHorizontalDualBounceSpec(
            swipe: .up, leftWidth: 366, rightWidth: 367, panelHeight: 280,
            dividerWidth: 1, reduceMotion: false, velocityY: -700
        )
        #expect(bounceUp != nil)
        if let bounceUp {
            #expect(bounceUp.slots.map(\.role) == [.currentUpper, .currentLower])
            #expect(bounceUp.slots[0].frame == CGRect(x: 0, y: 0, width: 366, height: 280))
            #expect(bounceUp.slots[1].frame == CGRect(x: 367, y: 0, width: 367, height: 280))
            #expect(bounceUp.dividerFrame == CGRect(x: 366, y: 0, width: 1, height: 280))
            #expect(bounceUp.stripSize == CGSize(width: 734, height: 280))
            #expect(bounceUp.bounceDeltaY < 0)
        }
    }

    @Test("D1.6.2 preset-aware factory overloads propagate animationProfile while preserving baseline constants")
    func d162PresetAwareSpecFactories() {
        let steady = PeriodSwipeFeelConfig(
            preset: .wenhuaSteady,
            speedScale: .slower135x,
            hapticsEnabled: true
        ).animationProfile(velocityY: 0)

        let strip = PeriodSwipeTransitionLayout.makeStripSpec(
            paneMode: .single(.lower),
            swipe: .up,
            upperHeight: 200,
            lowerHeight: 300,
            dividerHeight: 1,
            reduceMotion: false,
            velocityY: 0,
            animationProfile: steady
        )
        #expect(strip != nil)
        #expect(abs((strip?.duration ?? 0) - steady.duration) < 1e-6)
        #expect(strip?.animationProfile == steady)

        let horizStrip = PeriodSwipeTransitionLayout.makeHorizontalDualStripSpec(
            swipe: .down,
            leftWidth: 360,
            rightWidth: 360,
            panelHeight: 280,
            dividerWidth: 1,
            reduceMotion: false,
            velocityY: 0,
            animationProfile: steady
        )
        #expect(horizStrip?.animationProfile == steady)
        #expect(abs((horizStrip?.duration ?? 0) - steady.duration) < 1e-6)
    }
}
