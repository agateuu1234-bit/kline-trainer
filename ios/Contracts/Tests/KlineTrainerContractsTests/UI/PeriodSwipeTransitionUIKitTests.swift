// ios/Contracts/Tests/KlineTrainerContractsTests/UI/PeriodSwipeTransitionUIKitTests.swift
// B2.6.1 §1.4: 多周期竖滑跟手阻尼控制器、快照传送带、边界回弹与集成接线单测

#if canImport(UIKit)
import CoreGraphics
import Foundation
import SwiftUI
import Testing
import UIKit
@testable import KlineTrainerContracts

@Suite("B2.6.1 PeriodSwipeTransition UIKit Tests")
@MainActor
struct PeriodSwipeTransitionUIKitTests {

    private func makeDummySnapshot(color: UIColor = .systemBlue) -> UIImage {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 40))
        return renderer.image { ctx in
            color.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
        }
    }

    private func makeMultiPeriodEngine() -> TrainingEngine {
        func candle(_ p: Period, start: Int, end: Int, close: Double) -> KLineCandle {
            let dtIdx = TrainingSetPeriodSemantics.isCloseLabelled(p) ? end : start
            return KLineCandle(
                period: p, datetime: Int64(dtIdx) * 3600,
                open: 10, high: 11, low: 9, close: close,
                volume: 1000, amount: nil, ma66: nil,
                bollUpper: nil, bollMid: nil, bollLower: nil,
                macdDiff: nil, macdDea: nil, macdBar: nil,
                globalIndex: p == .m3 ? start : nil, endGlobalIndex: end
            )
        }
        let m3 = (0..<8).map { candle(.m3, start: $0, end: $0, close: 10 + Double($0) * 0.1) }
        let m15 = [candle(.m15, start: 0, end: 3, close: 10.3), candle(.m15, start: 4, end: 7, close: 10.7)]
        let m60 = [candle(.m60, start: 0, end: 3, close: 10.3), candle(.m60, start: 4, end: 7, close: 10.7)]
        let daily = [candle(.daily, start: 0, end: 7, close: 10.7)]
        let fees = FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true)
        return TrainingEngine(
            flow: NormalFlow(fees: fees, maxTick: 7),
            allCandles: [.m3: m3, .m15: m15, .m60: m60, .daily: daily],
            maxTick: 7,
            initialCapital: 100_000,
            initialCashBalance: 100_000,
            initialUpperPeriod: .m15,
            initialLowerPeriod: .m60,
            initialSessionPeriodOrder: [.m3, .m15, .m60, .daily]
        )
    }

    @Test("canStep reports dual and single mode boundary limits accurately")
    func canStepBoundaryAndSwitchable() {
        let engine = makeMultiPeriodEngine()
        let controller = PeriodSwipeTransitionController(isReduceMotionEnabled: { false })
        let order = engine.sessionPeriodOrder
        #expect(order.count >= 2)

        // Ensure we start from the first pair so `.toSmaller` is boundary and `.toLarger` (if >=3) or check both directions
        while controller.canStep(direction: .toSmaller, engine: engine) {
            engine.switchPeriodCombo(direction: .toSmaller)
        }
        #expect(controller.canStep(direction: .toSmaller, engine: engine) == false)
        if order.count >= 3 {
            #expect(controller.canStep(direction: .toLarger, engine: engine) == true)
        }

        // Move to largest dual pair
        while controller.canStep(direction: .toLarger, engine: engine) {
            engine.switchPeriodCombo(direction: .toLarger)
        }
        #expect(controller.canStep(direction: .toLarger, engine: engine) == false)

        // Single pane mode
        _ = engine.togglePaneMode(for: .upper)
        #expect(controller.canStep(direction: .toSmaller, engine: engine) == true)
    }

    @Test("updateDrag computes damped offsets, clears on Reduce Motion, and cancels mid-flight on began")
    func updateDragBehaviorAndReduceMotion() {
        let engine = makeMultiPeriodEngine()
        let controller = PeriodSwipeTransitionController(isReduceMotionEnabled: { false })
        controller.registerSnapshotProvider(for: .upper) { makeDummySnapshot() }
        controller.registerSnapshotProvider(for: .lower) { makeDummySnapshot() }

        controller.updateDrag(translationY: -60, phase: .began, engine: engine, panelHeight: 300)
        controller.updateDrag(translationY: -100, phase: .changed, engine: engine, panelHeight: 300)
        #expect(controller.liveOffsetY < 0)
        #expect(controller.lastDragOffsetY == controller.liveOffsetY)

        // Trigger animated switch so exitingSnapshot is active, then begin new drag -> must cancel first
        controller.performAnimatedSwitch(swipe: .up, engine: engine, panelHeight: 300, dividerHeight: 1)
        if engine.sessionPeriodOrder.count >= 3 {
            #expect(controller.exitingSnapshot != nil)
            controller.updateDrag(translationY: 0, phase: .began, engine: engine, panelHeight: 300)
            #expect(controller.exitingSnapshot == nil)
            #expect(controller.liveOffsetY == 0)
        }

        // Reduce Motion zeroes drag offsets
        let reduced = PeriodSwipeTransitionController(isReduceMotionEnabled: { true })
        reduced.updateDrag(translationY: -90, phase: .changed, engine: engine, panelHeight: 300)
        #expect(reduced.liveOffsetY == 0)
        #expect(reduced.lastDragOffsetY == 0)
    }

    @Test("performAnimatedSwitch captures exiting snapshot on valid switch and skips snapshot at boundary")
    func performAnimatedSwitchSnapshotAndBoundary() {
        let engine = makeMultiPeriodEngine()
        let controller = PeriodSwipeTransitionController(isReduceMotionEnabled: { false })
        var upperCaptures = 0
        var lowerCaptures = 0
        controller.registerSnapshotProvider(for: .upper) {
            upperCaptures += 1
            return makeDummySnapshot(color: .red)
        }
        controller.registerSnapshotProvider(for: .lower) {
            lowerCaptures += 1
            return makeDummySnapshot(color: .green)
        }

        // Move to smallest boundary first: swipe down must NOT capture snapshot
        while controller.canStep(direction: .toSmaller, engine: engine) {
            engine.switchPeriodCombo(direction: .toSmaller)
        }
        controller.updateDrag(translationY: 80, phase: .changed, engine: engine, panelHeight: 300)
        controller.performAnimatedSwitch(swipe: .down, engine: engine, panelHeight: 300, dividerHeight: 1)
        #expect(upperCaptures == 0)
        #expect(lowerCaptures == 0)
        #expect(controller.exitingSnapshot == nil)
        #expect(controller.lastDragOffsetY == 0)

        guard engine.sessionPeriodOrder.count >= 3 else { return }
        // Valid swipe up captures upper snapshot and sets conveyor frame-0 offsets
        controller.updateDrag(translationY: -70, phase: .changed, engine: engine, panelHeight: 300)
        let capturedDrag = controller.lastDragOffsetY
        #expect(capturedDrag < 0)
        controller.performAnimatedSwitch(swipe: .up, engine: engine, panelHeight: 300, dividerHeight: 1)
        #expect(upperCaptures == 1)
        #expect(lowerCaptures == 0)
        #expect(controller.exitingSnapshot != nil)
        #expect(controller.exitingSnapshotHeight == 300)
        #expect(abs(controller.liveOffsetY - (301 + capturedDrag)) < 1e-5)
        #expect(abs(controller.exitingOffsetY - capturedDrag) < 1e-5)
        #expect(controller.lastDragOffsetY == 0)

        // Stale completion token guard: cancel & switch again, old token must not clear active snapshot
        let oldToken = controller.generation
        controller.cancelTransition()
        controller.registerSnapshotProvider(for: .lower) {
            lowerCaptures += 1
            return makeDummySnapshot(color: .green)
        }
        controller.performAnimatedSwitch(swipe: .down, engine: engine, panelHeight: 300, dividerHeight: 1)
        #expect(controller.exitingSnapshot != nil)
        let activeToken = controller.generation
        #expect(activeToken != oldToken)
        controller.completeTransition(forToken: oldToken)
        #expect(controller.exitingSnapshot != nil)
        controller.completeTransition(forToken: activeToken)
        #expect(controller.exitingSnapshot == nil)
    }

    @Test("ChartGestureArbiter forwards vertical drag progress and terminates cleanly when periodSwipe fires")
    func arbiterForwardsVerticalSwipeProgress() {
        let arbiter = ChartGestureArbiter()
        var progressEvents: [(CGFloat, GesturePhase)] = []
        var swipes: [SwipeDirection] = []
        arbiter.onVerticalSwipeProgress = { y, phase in
            progressEvents.append((y, phase))
        }
        arbiter.onVerticalSwipe = { dir in
            swipes.append(dir)
        }

        arbiter.handleSinglePanForTesting(phase: .began, location: CGPoint(x: 100, y: 200), translation: .zero)
        arbiter.handleSinglePanForTesting(phase: .changed, location: CGPoint(x: 100, y: 170), translation: CGPoint(x: 0, y: -30))
        arbiter.handleSinglePanForTesting(phase: .changed, location: CGPoint(x: 100, y: 140), translation: CGPoint(x: 0, y: -60))
        arbiter.handleSinglePanForTesting(phase: .ended, location: CGPoint(x: 100, y: 130), translation: CGPoint(x: 0, y: -70))

        #expect(swipes == [.up])
        #expect(progressEvents.contains { $0.1 == .changed && $0.0 == -60 })
        // When periodSwipe fires on ended, ended does not duplicate spring-back progress
        #expect(progressEvents.last?.1 != .ended)

        // Small vertical drag below threshold emits ended spring-back progress and no period switch
        progressEvents.removeAll()
        swipes.removeAll()
        arbiter.handleSinglePanForTesting(phase: .began, location: CGPoint(x: 100, y: 200), translation: .zero)
        arbiter.handleSinglePanForTesting(phase: .changed, location: CGPoint(x: 100, y: 180), translation: CGPoint(x: 0, y: -20))
        arbiter.handleSinglePanForTesting(phase: .ended, location: CGPoint(x: 100, y: 180), translation: CGPoint(x: 0, y: -20))
        #expect(swipes.isEmpty)
        #expect(progressEvents.last?.1 == .ended)
    }

    @Test("TrainingView wires non-nil PeriodSwipeTransitionController to ChartPanelsContainer and ChartContainerView")
    func trainingViewWiresPeriodSwipeController() throws {
        let thisFile = URL(fileURLWithPath: #filePath)
        let repoRoot = thisFile
            .deletingLastPathComponent() // UI
            .deletingLastPathComponent() // KlineTrainerContractsTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // Contracts
            .deletingLastPathComponent() // ios
            .deletingLastPathComponent() // repo root
        let trainingViewURL = repoRoot
            .appendingPathComponent("ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingView.swift")
        let source = try String(contentsOf: trainingViewURL, encoding: .utf8)

        #expect(source.contains("@State private var periodSwipeController = PeriodSwipeTransitionController()"))
        #expect(source.contains("periodSwipeController: periodSwipeController"))

        // Also smoke-render hosted TrainingView cleanly on MainActor
        let engine = TrainingEngine.preview()
        let lifecycle = TrainingSessionLifecycle(engine: engine, coordinator: .preview())
        let view = TrainingView(
            lifecycle: lifecycle,
            onExit: {},
            onSessionEnded: { _ in },
            onReplaySettlement: { _ in }
        )
        let host = UIHostingController(rootView: view)
        host.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        host.view.layoutIfNeeded()
        #expect(host.view.bounds.size == CGSize(width: 390, height: 844))
    }

    private final class FlagBox: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false

        func trigger() {
            lock.withLock { value = true }
        }

        var isTriggered: Bool {
            lock.withLock { value }
        }
    }

    @Test("PeriodSwipeTransitionController snapshot registration does not trigger Observation invalidation across dual panels")
    func snapshotRegistrationDoesNotTriggerObservationInvalidation() {
        let engine = makeMultiPeriodEngine()
        let controller = PeriodSwipeTransitionController(isReduceMotionEnabled: { false })
        let upperView = KLineView(frame: CGRect(x: 0, y: 0, width: 390, height: 300))
        let lowerView = KLineView(frame: CGRect(x: 0, y: 0, width: 390, height: 300))
        let upperCoord = ChartContainerView.Coordinator(panel: .upper, engine: engine)
        let lowerCoord = ChartContainerView.Coordinator(panel: .lower, engine: engine)

        let upperInvalidated = FlagBox()
        withObservationTracking {
            upperCoord.sync(
                panel: .upper,
                engine: engine,
                view: upperView,
                periodSwipeController: controller
            )
            _ = controller.liveOffsetY
            _ = controller.exitingSnapshot
        } onChange: {
            upperInvalidated.trigger()
        }

        lowerCoord.sync(
            panel: .lower,
            engine: engine,
            view: lowerView,
            periodSwipeController: controller
        )
        #expect(upperInvalidated.isTriggered == false)

        let idleInvalidated = FlagBox()
        withObservationTracking {
            _ = controller.liveOffsetY
            _ = controller.exitingSnapshot
            _ = controller.exitingSnapshotHeight
            _ = controller.exitingOffsetY
        } onChange: {
            idleInvalidated.trigger()
        }
        controller.cancelTransition()
        #expect(idleInvalidated.isTriggered == false)
    }

    @Test("updateDrag cancels active mid-flight transition when a new drag starts on changed phase")
    func updateDragCancelsMidFlightTransitionOnChangedPhase() {
        let engine = makeMultiPeriodEngine()
        guard engine.sessionPeriodOrder.count >= 3 else { return }
        let controller = PeriodSwipeTransitionController(isReduceMotionEnabled: { false })
        controller.registerSnapshotProvider(for: .upper) { makeDummySnapshot() }
        controller.registerSnapshotProvider(for: .lower) { makeDummySnapshot() }

        controller.performAnimatedSwitch(swipe: .up, engine: engine, panelHeight: 300, dividerHeight: 1)
        #expect(controller.exitingSnapshot != nil)

        controller.updateDrag(translationY: -24, phase: .changed, engine: engine, panelHeight: 300)
        #expect(controller.exitingSnapshot == nil)
        #expect(controller.liveOffsetY < 0)

        controller.updateDrag(translationY: 0, phase: .ended, engine: engine, panelHeight: 300)
        #expect(controller.lastDragOffsetY == 0)
    }

    @Test("incoming preview snapshot caches once per drag direction, clears on direction flip, and completes cancel snap-back cleanly")
    func incomingPreviewCachingAndCancelCleanup() {
        let engine = makeMultiPeriodEngine() // initial: .m15 upper, .m60 lower, order: [.m3, .m15, .m60, .daily]
        let controller = PeriodSwipeTransitionController(isReduceMotionEnabled: { false })
        var renderRequests: [(Period, PanelId)] = []
        controller.registerIncomingPreviewProvider(for: .upper) { period, panel in
            renderRequests.append((period, panel))
            return makeDummySnapshot(color: .orange)
        }
        controller.registerIncomingPreviewProvider(for: .lower) { period, panel in
            renderRequests.append((period, panel))
            return makeDummySnapshot(color: .purple)
        }

        // Start dragging up (.toLarger -> next incoming is .daily with .lower template)
        controller.updateDrag(translationY: -20, phase: .began, engine: engine, panelHeight: 300, dividerHeight: 1)
        #expect(controller.incomingSnapshot != nil)
        #expect(controller.incomingDirection == .toLarger)
        #expect(controller.incomingBaseOffsetY == 602)
        #expect(renderRequests.count == 1)
        #expect(renderRequests.first?.0 == .daily)
        #expect(renderRequests.first?.1 == .lower)

        // Subsequent .changed in same direction reuses cached snapshot (no redundant offscreen renders)
        controller.updateDrag(translationY: -45, phase: .changed, engine: engine, panelHeight: 300, dividerHeight: 1)
        controller.updateDrag(translationY: -80, phase: .changed, engine: engine, panelHeight: 300, dividerHeight: 1)
        #expect(renderRequests.count == 1)
        #expect(abs(controller.liveOffsetY - (-80)) < 1e-6)

        // Reverse drag across 0 (.toSmaller -> next incoming is .m3 with .upper template)
        controller.updateDrag(translationY: 24, phase: .changed, engine: engine, panelHeight: 300, dividerHeight: 1)
        #expect(renderRequests.count == 2)
        #expect(renderRequests.last?.0 == .m3)
        #expect(renderRequests.last?.1 == .upper)
        #expect(controller.incomingDirection == .toSmaller)
        #expect(controller.incomingBaseOffsetY == -301)

        // Ended without switch keeps incomingSnapshot until cancel snap-back token completes
        let tokenBeforeEnd = controller.generation
        controller.updateDrag(translationY: 18, phase: .ended, engine: engine, panelHeight: 300, dividerHeight: 1)
        #expect(controller.generation != tokenBeforeEnd)
        #expect(controller.incomingSnapshot != nil)
        controller.completeCancelSnapBack(forToken: controller.generation)
        #expect(controller.incomingSnapshot == nil)
        #expect(controller.incomingBaseOffsetY == 0)
    }

    @Test("ChartGestureArbiter fast flick triggers onVerticalSwipe with velocityY and RenderStateBuilder.makePeriodPreview is read-only")
    func fastFlickVelocityAndReadOnlyPeriodPreview() {
        let engine = makeMultiPeriodEngine()
        let beforeUpper = engine.upperPanel
        let beforeLower = engine.lowerPanel

        let previewState = RenderStateBuilder.makePeriodPreview(
            engine: engine,
            period: .daily,
            templatePanel: .lower,
            bounds: CGRect(x: 0, y: 0, width: 390, height: 280),
            topBarStyle: .fusedLeadingPeriodTrailingToggle
        )
        #expect(previewState.panel.period == .daily)
        #expect(!previewState.visibleCandles.isEmpty)
        #expect(engine.upperPanel == beforeUpper)
        #expect(engine.lowerPanel == beforeLower)

        let arbiter = ChartGestureArbiter()
        var capturedSwipes: [(SwipeDirection, CGFloat)] = []
        arbiter.onVerticalSwipe = { dir in
            capturedSwipes.append((dir, arbiter.lastVerticalSwipeVelocityY))
        }
        arbiter.handleSinglePanForTesting(phase: .began, location: CGPoint(x: 120, y: 200), translation: .zero)
        arbiter.handleSinglePanForTesting(phase: .changed, location: CGPoint(x: 120, y: 186), translation: CGPoint(x: 0, y: -14))
        arbiter.handleSinglePanForTesting(
            phase: .ended,
            location: CGPoint(x: 120, y: 178),
            translation: CGPoint(x: 0, y: -22),
            velocityX: 0,
            velocityY: -620
        )
        #expect(capturedSwipes.count == 1)
        #expect(capturedSwipes.first?.0 == .up)
        #expect(capturedSwipes.first?.1 == -620)
        #expect(arbiter.lastVerticalSwipeVelocityY == 0)
    }

    @Test("ChartContainerView.Coordinator incoming preview respects regular size class sub-chart capacity parity")
    func incomingPreviewRespectsRegularSizeClassCapacityParity() throws {
        let engine = makeMultiPeriodEngine()
        var subConfig = ChartIndicatorConfig.default
        subConfig.setSubChartSlot(0, items: [.vol])
        subConfig.setSubChartSlot(1, items: [.macd])
        subConfig.setSubChartSlot(2, items: [.rsi])
        subConfig.setSubChartSlot(3, items: [.kdj])
        engine.chartIndicatorConfig = subConfig

        let klineView = KLineView(frame: CGRect(x: 0, y: 0, width: 800, height: 300))
        #expect(klineView.traitCollection.horizontalSizeClass == .regular)
        #expect(klineView.traitCollection.verticalSizeClass == .regular)

        let controller = PeriodSwipeTransitionController(isReduceMotionEnabled: { false })
        let coord = ChartContainerView.Coordinator(panel: .lower, engine: engine)
        coord.sync(panel: .lower, engine: engine, view: klineView, periodSwipeController: controller)
        coord.rebuildRenderState(bounds: klineView.bounds)

        #expect(klineView.renderState.subCharts.count == 4)
        let previewState = try #require(coord.makeIncomingPreviewState(period: .daily, templatePanel: .lower))
        #expect(previewState.subCharts.count == 4)

        let compactPreview = RenderStateBuilder.makePeriodPreview(
            engine: engine,
            period: .daily,
            templatePanel: .lower,
            bounds: klineView.bounds,
            maxVisibleSubCharts: 2
        )
        #expect(compactPreview.subCharts.count == 2)
    }
}
#endif
