// ios/Contracts/Tests/KlineTrainerContractsTests/ChartEngine/ChartPencilGesturePolicyTests.swift

import CoreGraphics
import Testing
@testable import KlineTrainerContracts

@Suite("ChartPencilGesturePolicyTests")
struct ChartPencilGesturePolicyTests {

    @Test("Single-touch interactions allow both direct finger and Apple Pencil; multitouch requires direct finger")
    func touchKindPolicies() {
        #expect(ChartPencilGesturePolicy.singleTouchAllowedKinds == [.direct, .pencil])
        #expect(ChartPencilGesturePolicy.multiTouchAllowedKinds == [.direct])
    }

    @Test("Long-press allowableMovement accommodates Apple Pencil nib micro-slip")
    func longPressAllowableMovement() {
        #expect(ChartPencilGesturePolicy.longPressAllowableMovement == 18)
    }

    @Test("System Scribble interaction is disabled on the custom K-line canvas")
    func scribbleDisabledOnCanvas() {
        #expect(ChartPencilGesturePolicy.shouldBeginScribbleOnCanvas == false)
    }

    @Test("Single-touch hit candidate filter accepts direct & pencil and rejects indirect")
    func singleTouchCandidateFiltering() {
        #expect(ChartPencilGesturePolicy.acceptsSingleTouchCandidate(.direct) == true)
        #expect(ChartPencilGesturePolicy.acceptsSingleTouchCandidate(.pencil) == true)
        #expect(ChartPencilGesturePolicy.acceptsSingleTouchCandidate(.indirect) == false)
    }
}

#if canImport(UIKit)
import UIKit

@Suite("ChartPencilGesturePolicy UIKit Recognizer & Scribble Tests")
@MainActor
struct ChartPencilGesturePolicyUIKitTests {

    @Test("ChartGestureArbiter configures allowedTouchTypes and longPress tolerance for Apple Pencil")
    func arbiterConfiguresRecognizerTouchTypesAndTolerance() throws {
        let view = UIView(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
        let arbiter = ChartGestureArbiter()
        arbiter.attach(to: view)

        let expectedSingle = [
            NSNumber(value: UITouch.TouchType.direct.rawValue),
            NSNumber(value: UITouch.TouchType.pencil.rawValue)
        ]
        let expectedMulti = [
            NSNumber(value: UITouch.TouchType.direct.rawValue)
        ]

        let single = try #require(arbiter.singlePanRecognizerForTesting)
        let twoFinger = try #require(arbiter.twoFingerPanRecognizerForTesting)
        let pinch = try #require(arbiter.pinchRecognizerForTesting)
        let longPress = try #require(arbiter.longPressRecognizerForTesting)
        let tap = try #require(arbiter.tapRecognizerForTesting)

        #expect(single.allowedTouchTypes == expectedSingle)
        #expect(tap.allowedTouchTypes == expectedSingle)
        #expect(longPress.allowedTouchTypes == expectedSingle)
        #expect(longPress.allowableMovement == ChartPencilGesturePolicy.longPressAllowableMovement)
        #expect(twoFinger.allowedTouchTypes == expectedMulti)
        #expect(pinch.allowedTouchTypes == expectedMulti)
    }

    @Test("KLineView installs UIScribbleInteraction that disables system Scribble on canvas")
    func klineViewDisablesScribbleInteraction() throws {
        let view = KLineView(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
        let scribble = try #require(view.interactions.compactMap { $0 as? UIScribbleInteraction }.first)
        let delegate = try #require(scribble.delegate)
        #expect(delegate === view)
        #expect(delegate.scribbleInteraction?(scribble, shouldBeginAt: CGPoint(x: 50, y: 50)) == false)
    }
}
#endif
