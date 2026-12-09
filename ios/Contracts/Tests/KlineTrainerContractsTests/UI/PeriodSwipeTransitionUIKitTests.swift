// ios/Contracts/Tests/KlineTrainerContractsTests/UI/PeriodSwipeTransitionUIKitTests.swift
// B2.6.1 §1.4: 多周期竖滑 CoreAnimation 刚体传送带控制器、快切不乱跳与零重算集成单测

#if canImport(UIKit)
import CoreGraphics
import Foundation
import Observation
import QuartzCore
import SwiftUI
import Testing
import UIKit
@testable import KlineTrainerContracts

@Suite("B2.6.1 PeriodSwipeTransition UIKit Tests")
@MainActor
struct PeriodSwipeTransitionUIKitTests {

    private func makeDummySnapshot(
        color: UIColor = .systemBlue,
        size: CGSize = CGSize(width: 390, height: 300)
    ) -> PanelSnapshot {
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        let image = renderer.image { ctx in
            color.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
        }
        return PanelSnapshot(image: image, size: size)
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

        while controller.canStep(direction: .toSmaller, engine: engine) {
            engine.switchPeriodCombo(direction: .toSmaller)
        }
        #expect(controller.canStep(direction: .toSmaller, engine: engine) == false)
        if order.count >= 3 {
            #expect(controller.canStep(direction: .toLarger, engine: engine) == true)
        }

        while controller.canStep(direction: .toLarger, engine: engine) {
            engine.switchPeriodCombo(direction: .toLarger)
        }
        #expect(controller.canStep(direction: .toLarger, engine: engine) == false)

        _ = engine.togglePaneMode(for: .upper)
        #expect(controller.canStep(direction: .toSmaller, engine: engine) == true)
    }

    @Test("performAnimatedSwitch builds rigid CoreAnimation strip in dual mode, skips boundaries, and handles rapid consecutive switches")
    func performAnimatedSwitchDualConveyorAndTokens() throws {
        let engine = makeMultiPeriodEngine()
        let controller = PeriodSwipeTransitionController(isReduceMotionEnabled: { false })
        let hostView = PeriodConveyorHostView(frame: CGRect(x: 0, y: 0, width: 390, height: 601))
        controller.attachHostView(hostView)

        var preCaptures = 0
        var postCaptures = 0
        controller.registerPreSwitchSnapshotProvider(for: .upper) {
            preCaptures += 1
            return makeDummySnapshot(color: .red, size: CGSize(width: 390, height: 300))
        }
        controller.registerPreSwitchSnapshotProvider(for: .lower) {
            preCaptures += 1
            return makeDummySnapshot(color: .green, size: CGSize(width: 390, height: 300))
        }
        controller.registerPostSwitchSnapshotProvider(for: .upper) {
            postCaptures += 1
            return makeDummySnapshot(color: .blue, size: CGSize(width: 390, height: 300))
        }
        controller.registerPostSwitchSnapshotProvider(for: .lower) {
            postCaptures += 1
            return makeDummySnapshot(color: .orange, size: CGSize(width: 390, height: 300))
        }

        // At smallest boundary (.m3 / .m15), swipe down triggers boundary bounce without switching period or capturing post snapshots
        while controller.canStep(direction: .toSmaller, engine: engine) {
            engine.switchPeriodCombo(direction: .toSmaller)
        }
        let minPair = (engine.upperPanel.period, engine.lowerPanel.period)
        controller.performAnimatedSwitch(swipe: .down, engine: engine, velocityY: 500)
        #expect((engine.upperPanel.period, engine.lowerPanel.period) == minPair)
        #expect(preCaptures == 2)
        #expect(postCaptures == 0)
        #expect(controller.isAnimating == true)
        #expect(controller.activeBoundaryBounceSpec != nil)
        #expect(hostView.activeBounceContentViewForTesting != nil)
        controller.cancelTransition()
        #expect(hostView.subviews.isEmpty)
        preCaptures = 0
        postCaptures = 0

        // Move back to (.m15, .m60) so both .up and .down are switchable
        engine.switchPeriodCombo(direction: .toLarger)
        #expect(engine.upperPanel.period == .m15 && engine.lowerPanel.period == .m60)

        // Swipe up -> (.m60, .daily): 1 pre capture + 2 post captures, 3 image views + 2 dividers, CABasicAnimation attached
        controller.performAnimatedSwitch(swipe: .up, engine: engine, velocityY: -900)
        #expect(engine.upperPanel.period == .m60 && engine.lowerPanel.period == .daily)
        #expect(preCaptures == 1)
        #expect(postCaptures == 2)
        #expect(controller.isAnimating == true)

        let upStrip = try #require(hostView.activeStripViewForTesting)
        #expect(hostView.subviews.count == 1)
        #expect(upStrip.subviews.filter { $0 is UIImageView }.count == 3)
        #expect(upStrip.subviews.filter { !($0 is UIImageView) }.count == 2)
        let upAnim = try #require(upStrip.layer.animation(forKey: "periodConveyorSlide") as? CABasicAnimation)
        #expect(upAnim.fromValue as? CGFloat == 0)
        #expect(abs((upAnim.toValue as? CGFloat ?? 0) - (-301)) < 1e-5)

        let staleToken = controller.generation
        // Rapid consecutive swipe down mid-flight -> cancels old strip cleanly and creates new 1 strip
        controller.performAnimatedSwitch(swipe: .down, engine: engine, velocityY: 450)
        #expect(engine.upperPanel.period == .m15 && engine.lowerPanel.period == .m60)
        #expect(hostView.subviews.count == 1)
        let downStrip = try #require(hostView.activeStripViewForTesting)
        #expect(downStrip !== upStrip)
        #expect(downStrip.subviews.filter { $0 is UIImageView }.count == 3)
        let downAnim = try #require(downStrip.layer.animation(forKey: "periodConveyorSlide") as? CABasicAnimation)
        #expect(abs((downAnim.toValue as? CGFloat ?? 0) - 301) < 1e-5)

        // Stale completion token must NOT tear down the newer active strip
        controller.completeTransition(forToken: staleToken)
        #expect(controller.isAnimating == true)
        #expect(hostView.subviews.count == 1)

        // Active completion token tears down cleanly
        controller.completeTransition(forToken: controller.generation)
        #expect(controller.isAnimating == false)
        #expect(hostView.subviews.isEmpty)
    }

    @Test("performAnimatedSwitch single pane mode mounts 2-slot conveyor with zero dividers and cancelTransition clears synchronously")
    func singlePaneConveyorAndCancel() throws {
        let engine = makeMultiPeriodEngine()
        _ = engine.togglePaneMode(for: .upper)
        #expect(engine.paneMode == .single(.upper))

        let controller = PeriodSwipeTransitionController(isReduceMotionEnabled: { false })
        let hostView = PeriodConveyorHostView(frame: CGRect(x: 0, y: 0, width: 390, height: 540))
        controller.attachHostView(hostView)

        controller.registerPreSwitchSnapshotProvider(for: .upper) {
            makeDummySnapshot(color: .purple, size: CGSize(width: 390, height: 540))
        }
        controller.registerPostSwitchSnapshotProvider(for: .upper) {
            makeDummySnapshot(color: .cyan, size: CGSize(width: 390, height: 540))
        }

        controller.performAnimatedSwitch(swipe: .up, engine: engine, velocityY: -600)
        #expect(controller.isAnimating == true)
        let strip = try #require(hostView.activeStripViewForTesting)
        #expect(strip.subviews.filter { $0 is UIImageView }.count == 2)
        #expect(strip.subviews.filter { !($0 is UIImageView) }.isEmpty)
        let anim = try #require(strip.layer.animation(forKey: "periodConveyorSlide") as? CABasicAnimation)
        #expect(anim.toValue as? CGFloat == -540)

        controller.cancelTransition()
        #expect(controller.isAnimating == false)
        #expect(hostView.subviews.isEmpty)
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

    @Test("TrainingView wires PeriodConveyorOverlayView with zero Observation invalidations on switch or cancel")
    func trainingViewWiringAndZeroObservationInvalidation() throws {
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
        #expect(source.contains("PeriodConveyorOverlayView(controller: periodSwipeController)"))

        let engine = makeMultiPeriodEngine()
        let controller = PeriodSwipeTransitionController(isReduceMotionEnabled: { false })
        let hostView = PeriodConveyorHostView(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
        controller.attachHostView(hostView)
        controller.registerPreSwitchSnapshotProvider(for: .upper) { makeDummySnapshot(size: CGSize(width: 390, height: 300)) }
        controller.registerPreSwitchSnapshotProvider(for: .lower) { makeDummySnapshot(size: CGSize(width: 390, height: 300)) }
        controller.registerPostSwitchSnapshotProvider(for: .upper) { makeDummySnapshot(size: CGSize(width: 390, height: 300)) }
        controller.registerPostSwitchSnapshotProvider(for: .lower) { makeDummySnapshot(size: CGSize(width: 390, height: 300)) }

        let syncTriggered = FlagBox()
        let upperView = KLineView(frame: CGRect(x: 0, y: 0, width: 390, height: 300))
        let lowerView = KLineView(frame: CGRect(x: 0, y: 0, width: 390, height: 300))
        let upperCoord = ChartContainerView.Coordinator(panel: .upper, engine: engine)
        let lowerCoord = ChartContainerView.Coordinator(panel: .lower, engine: engine)
        withObservationTracking {
            upperCoord.sync(panel: .upper, engine: engine, view: upperView, periodSwipeController: controller)
            _ = controller.isAnimating
            _ = controller.activeStripSpec
        } onChange: {
            syncTriggered.trigger()
        }
        lowerCoord.sync(panel: .lower, engine: engine, view: lowerView, periodSwipeController: controller)
        #expect(syncTriggered.isTriggered == false)

        let animTriggered = FlagBox()
        withObservationTracking {
            _ = controller.isAnimating
            _ = controller.activeStripSpec
            _ = controller.generation
        } onChange: {
            animTriggered.trigger()
        }
        controller.performAnimatedSwitch(swipe: .up, engine: engine)
        controller.cancelTransition()
        #expect(animTriggered.isTriggered == false)

        // Smoke-render hosted TrainingView cleanly on MainActor
        let previewEngine = TrainingEngine.preview()
        let lifecycle = TrainingSessionLifecycle(engine: previewEngine, coordinator: .preview())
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

    @Test("ChartGestureArbiter fast flick triggers onVerticalSwipe with velocityY")
    func arbiterFastFlickVelocity() {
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

    @Test("ChartContainerView.Coordinator post-switch snapshot updates isPanelActive and preserves regular size class sub-chart capacity parity")
    func coordinatorPostSwitchSnapshotParity() throws {
        let engine = makeMultiPeriodEngine()
        var subConfig = ChartIndicatorConfig.default
        subConfig.setSubChartSlot(0, items: [.vol])
        subConfig.setSubChartSlot(1, items: [.macd])
        subConfig.setSubChartSlot(2, items: [.rsi])
        subConfig.setSubChartSlot(3, items: [.kdj])
        engine.chartIndicatorConfig = subConfig

        let controller = PeriodSwipeTransitionController(isReduceMotionEnabled: { false })
        let hostView = PeriodConveyorHostView(frame: CGRect(x: 0, y: 0, width: 800, height: 601))
        controller.attachHostView(hostView)

        let upperView = KLineView(frame: CGRect(x: 0, y: 0, width: 800, height: 300))
        let lowerView = KLineView(frame: CGRect(x: 0, y: 0, width: 800, height: 300))
        let upperCoord = ChartContainerView.Coordinator(panel: .upper, engine: engine)
        let lowerCoord = ChartContainerView.Coordinator(panel: .lower, engine: engine)

        upperCoord.sync(panel: .upper, engine: engine, view: upperView, periodSwipeController: controller)
        lowerCoord.sync(panel: .lower, engine: engine, view: lowerView, periodSwipeController: controller)
        upperCoord.rebuildRenderState(bounds: upperView.bounds)
        lowerCoord.rebuildRenderState(bounds: lowerView.bounds)

        #expect(upperView.renderState.subCharts.count == 4)
        #expect(lowerView.renderState.subCharts.count == 4)

        controller.performAnimatedSwitch(swipe: .up, engine: engine, velocityY: -700)
        #expect(upperView.renderState.panel.period == .m60)
        #expect(lowerView.renderState.panel.period == .daily)
        #expect(upperView.renderState.subCharts.count == 4)
        #expect(lowerView.renderState.subCharts.count == 4)
        #expect(controller.isAnimating == true)
        controller.cancelTransition()
    }

    @Test("Owner-scoped provider unregistration survives Single <-> Dual dismantleUIView out-of-order teardown")
    func ownerScopedProviderSurvivalAcrossSingleDualSwitches() {
        final class OwnerToken {}

        let engine = makeMultiPeriodEngine()
        let controller = PeriodSwipeTransitionController(isReduceMotionEnabled: { false })
        let hostView = PeriodConveyorHostView(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
        controller.attachHostView(hostView)

        let upperSingleOwnerA = OwnerToken()
        let upperDualOwnerB = OwnerToken()
        let lowerDualOwner = OwnerToken()
        let upperSingleOwnerC = OwnerToken()

        // 1. Enter in .single(.upper), register owner A
        _ = engine.togglePaneMode(for: .upper)
        #expect(engine.paneMode == .single(.upper))
        controller.registerPreSwitchSnapshotProvider(for: .upper, owner: upperSingleOwnerA) {
            makeDummySnapshot(size: CGSize(width: 390, height: 550))
        }
        controller.registerPostSwitchSnapshotProvider(for: .upper, owner: upperSingleOwnerA) {
            makeDummySnapshot(size: CGSize(width: 390, height: 550))
        }

        // 2. Switch to .dual: new owner B registers BEFORE old owner A calls dismantleUIView
        _ = engine.togglePaneMode(for: .upper)
        #expect(engine.paneMode == .dual)
        controller.registerPreSwitchSnapshotProvider(for: .upper, owner: upperDualOwnerB) {
            makeDummySnapshot(size: CGSize(width: 390, height: 300))
        }
        controller.registerPostSwitchSnapshotProvider(for: .upper, owner: upperDualOwnerB) {
            makeDummySnapshot(size: CGSize(width: 390, height: 300))
        }
        controller.registerPreSwitchSnapshotProvider(for: .lower, owner: lowerDualOwner) {
            makeDummySnapshot(size: CGSize(width: 390, height: 300))
        }
        controller.registerPostSwitchSnapshotProvider(for: .lower, owner: lowerDualOwner) {
            makeDummySnapshot(size: CGSize(width: 390, height: 300))
        }
        // Old dismantleUIView fires afterward
        controller.unregisterSnapshotProviders(for: .upper, owner: upperSingleOwnerA)

        controller.performAnimatedSwitch(swipe: .up, engine: engine, velocityY: -650)
        #expect(controller.isAnimating == true)
        #expect(controller.activeStripSpec != nil)
        #expect(hostView.activeStripViewForTesting != nil)
        controller.cancelTransition()

        // 3. Switch back to .single(.upper): owner C registers BEFORE owner B dismantles
        _ = engine.togglePaneMode(for: .upper)
        #expect(engine.paneMode == .single(.upper))
        controller.registerPreSwitchSnapshotProvider(for: .upper, owner: upperSingleOwnerC) {
            makeDummySnapshot(size: CGSize(width: 390, height: 550))
        }
        controller.registerPostSwitchSnapshotProvider(for: .upper, owner: upperSingleOwnerC) {
            makeDummySnapshot(size: CGSize(width: 390, height: 550))
        }
        controller.unregisterSnapshotProviders(for: .upper, owner: upperDualOwnerB)
        controller.unregisterSnapshotProviders(for: .lower, owner: lowerDualOwner)

        controller.performAnimatedSwitch(swipe: .down, engine: engine, velocityY: 650)
        #expect(controller.isAnimating == true)
        #expect(controller.activeStripSpec != nil)
        #expect(hostView.activeStripViewForTesting != nil)
        controller.cancelTransition()
    }

    @Test("ChartDrawingTapBridge owner-scoped unregister ignores stale owner after new panel registration")
    func drawingTapBridgeOwnerScopedUnregister() {
        final class OwnerToken {}

        let bridge = ChartDrawingTapBridge()
        let ownerA = OwnerToken()
        let ownerB = OwnerToken()
        var tappedByA = 0
        var tappedByB = 0

        bridge.register(panel: .upper, owner: ownerA) { _ in tappedByA += 1 }
        bridge.register(panel: .upper, owner: ownerB) { _ in tappedByB += 1 }
        bridge.unregister(panel: .upper, owner: ownerA)

        bridge.forwardTap(to: .upper, point: CGPoint(x: 10, y: 10))
        #expect(tappedByA == 0)
        #expect(tappedByB == 1)

        bridge.unregister(panel: .upper, owner: ownerB)
        bridge.forwardTap(to: .upper, point: CGPoint(x: 10, y: 10))
        #expect(tappedByB == 1)
    }

    @Test("Boundary bounce animates dual/single borders with opaque backdrop, preserves D31 session, respects ReduceMotion, and emits zero @Observable invalidations")
    func boundaryBounceDualSingleReduceMotionD31AndZeroInvalidations() throws {
        let engine = makeMultiPeriodEngine()
        var reduceMotion = false
        let controller = PeriodSwipeTransitionController(isReduceMotionEnabled: { reduceMotion })
        let hostView = PeriodConveyorHostView(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
        controller.attachHostView(hostView)

        controller.registerPreSwitchSnapshotProvider(for: .upper) {
            makeDummySnapshot(color: .blue, size: CGSize(width: 390, height: 299.5))
        }
        controller.registerPreSwitchSnapshotProvider(for: .lower) {
            makeDummySnapshot(color: .green, size: CGSize(width: 390, height: 300))
        }

        // Observe controller to confirm zero @Observable invalidations during bounce
        let bounceObserved = FlagBox()
        withObservationTracking {
            _ = controller.isAnimating
            _ = controller.activeBoundaryBounceSpec
        } onChange: {
            bounceObserved.trigger()
        }

        // 1) Dual max boundary (.m60 / .daily), swipe .up -> bounceDeltaY < 0, Keyframe animation attached, opaque backdrop
        while controller.canStep(direction: .toLarger, engine: engine) {
            engine.switchPeriodCombo(direction: .toLarger)
        }
        // Enter drawing tool mode to confirm D31 drawing session is completely untouched by boundary bounce
        engine.recordRenderBounds(CGRect(x: 0, y: 0, width: 390, height: 300), panel: .upper)
        engine.recordRenderBounds(CGRect(x: 0, y: 0, width: 390, height: 300), panel: .lower)
        engine.beginDrawingSession(tool: .trend)
        engine.setActivePanel(.upper)
        #expect(engine.drawingSession.drawingModeActive == true)
        #expect(engine.drawingSession.activeDrawingTool == .trend)
        #expect(engine.activePanel == .upper)

        let maxRevBefore = engine.periodStateRevision
        controller.performAnimatedSwitch(swipe: .up, engine: engine, velocityY: -1200)
        #expect(engine.periodStateRevision == maxRevBefore)
        #expect(engine.drawingSession.drawingModeActive == true)
        #expect(engine.drawingSession.activeDrawingTool == .trend)
        #expect(engine.activePanel == .upper)
        #expect(controller.isAnimating == true)
        let dualSpec = try #require(controller.activeBoundaryBounceSpec)
        #expect(dualSpec.bounceDeltaY < 0)
        let dualBackdrop = try #require(hostView.activeStripViewForTesting)
        #expect(dualBackdrop.isOpaque == true)
        #expect(dualBackdrop.backgroundColor != nil && dualBackdrop.backgroundColor != .clear)
        let dualContent = try #require(hostView.activeBounceContentViewForTesting)
        #expect(dualContent.layer.animation(forKey: "periodBoundaryBounce") is CAKeyframeAnimation)

        // Stale token completion does NOT clear active animation after generation advances
        let staleToken = controller.generation
        controller.performAnimatedSwitch(swipe: .up, engine: engine, velocityY: -800)
        let freshToken = controller.generation
        #expect(freshToken != staleToken)
        controller.completeTransition(forToken: staleToken)
        #expect(controller.isAnimating == true)
        #expect(hostView.activeBounceContentViewForTesting != nil)

        controller.completeTransition(forToken: freshToken)
        #expect(controller.isAnimating == false)
        #expect(controller.activeBoundaryBounceSpec == nil)
        #expect(hostView.subviews.isEmpty)

        // 2) Single pane min boundary (.m3), swipe .down -> bounceDeltaY > 0
        while controller.canStep(direction: .toSmaller, engine: engine) {
            engine.switchPeriodCombo(direction: .toSmaller)
        }
        _ = engine.togglePaneMode(for: .upper)
        #expect(engine.paneMode == .single(.upper))
        controller.performAnimatedSwitch(swipe: .down, engine: engine, velocityY: 900)
        let singleSpec = try #require(controller.activeBoundaryBounceSpec)
        #expect(singleSpec.slots.map(\.role) == [.currentSingle])
        #expect(singleSpec.bounceDeltaY > 0)
        #expect(controller.isAnimating == true)
        controller.cancelTransition()
        #expect(controller.isAnimating == false)
        #expect(hostView.subviews.isEmpty)

        // 3) Reduce Motion enabled at boundary -> no strip / no bounce / no period change
        reduceMotion = true
        let revBeforeRM = engine.periodStateRevision
        controller.performAnimatedSwitch(swipe: .down, engine: engine, velocityY: 900)
        #expect(engine.periodStateRevision == revBeforeRM)
        #expect(controller.isAnimating == false)
        #expect(controller.activeBoundaryBounceSpec == nil)
        #expect(hostView.subviews.isEmpty)
        #expect(bounceObserved.isTriggered == false)
    }

    @Test("Dual swipe controller + KLineView renderState parity preserves surviving period zoom and scrolled offset")
    func dualSwipeRenderStateParityPreservesSurvivingPeriodViewport() {
        let count = 200
        func makeSeries(period: Period) -> [KLineCandle] {
            (0..<count).map { i in
                KLineCandle(
                    period: period, datetime: Int64(i) * 180,
                    open: 10, high: 11, low: 9, close: 10 + Double(i) * 0.05,
                    volume: 100, amount: nil, ma66: nil,
                    bollUpper: nil, bollMid: nil, bollLower: nil,
                    macdDiff: nil, macdDea: nil, macdBar: nil,
                    globalIndex: i, endGlobalIndex: i
                )
            }
        }
        let engine = TrainingEngine(
            flow: NormalFlow(fees: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true), maxTick: count - 1),
            allCandles: [
                .m3: makeSeries(period: .m3),
                .m15: makeSeries(period: .m15),
                .m60: makeSeries(period: .m60),
                .daily: makeSeries(period: .daily)
            ],
            maxTick: count - 1,
            initialTick: count - 1,
            initialCapital: 100_000,
            initialCashBalance: 100_000,
            initialUpperPeriod: .m15,
            initialLowerPeriod: .m60,
            initialSessionPeriodOrder: [.m3, .m15, .m60, .daily]
        )
        let bounds = CGRect(x: 0, y: 0, width: 390, height: 300)
        engine.recordRenderBounds(bounds, panel: .upper)
        engine.recordRenderBounds(bounds, panel: .lower)

        // Zoom lower (.m60) to 44 and scroll into history
        engine.applyPinch(scale: 1.0, focusX: 195, phase: .began, panel: .lower)
        engine.applyPinch(scale: 80.0 / 44.0, focusX: 195, phase: .changed, panel: .lower)
        engine.applyPinch(scale: 80.0 / 44.0, focusX: 195, phase: .ended, panel: .lower)
        engine.beginPan(panel: .lower)
        engine.applyPanOffset(deltaPixels: 140, renderBounds: bounds, panel: .lower)
        engine.endPan(velocity: 0, panel: .lower)

        let controller = PeriodSwipeTransitionController(isReduceMotionEnabled: { false })
        let hostView = PeriodConveyorHostView(frame: CGRect(x: 0, y: 0, width: 390, height: 601))
        controller.attachHostView(hostView)

        let upperView = KLineView(frame: bounds)
        let lowerView = KLineView(frame: bounds)
        let upperCoord = ChartContainerView.Coordinator(panel: .upper, engine: engine)
        let lowerCoord = ChartContainerView.Coordinator(panel: .lower, engine: engine)
        upperCoord.attach(to: upperView)
        lowerCoord.attach(to: lowerView)
        upperCoord.sync(panel: .upper, engine: engine, view: upperView, periodSwipeController: controller)
        lowerCoord.sync(panel: .lower, engine: engine, view: lowerView, periodSwipeController: controller)
        upperCoord.rebuildRenderState(bounds: bounds)
        lowerCoord.rebuildRenderState(bounds: bounds)

        let preLowerState = lowerView.renderState
        #expect(preLowerState.panel.period == .m60)
        #expect(preLowerState.panel.visibleCount == 44)
        #expect(preLowerState.panel.offset > 0)

        controller.performAnimatedSwitch(swipe: .up, engine: engine, velocityY: -700)

        let postUpperState = upperView.renderState
        #expect(postUpperState.panel.period == .m60)
        #expect(postUpperState.panel.visibleCount == preLowerState.panel.visibleCount)
        #expect(abs(postUpperState.panel.offset - preLowerState.panel.offset) < 1e-6)
        #expect(postUpperState.visibleCandles.map(\.datetime) == preLowerState.visibleCandles.map(\.datetime))
        controller.cancelTransition()
    }

    @Test func performAnimatedSwitchHorizontalDualConveyorAndBoundaryBounce() {
        let engine = makeMultiPeriodEngine()
        let controller = PeriodSwipeTransitionController(isReduceMotionEnabled: { false })
        controller.dualPaneAxis = .horizontal
        let hostView = PeriodConveyorHostView(frame: CGRect(x: 0, y: 0, width: 734, height: 280))
        controller.attachHostView(hostView)

        controller.registerPreSwitchSnapshotProvider(for: .upper) {
            makeDummySnapshot(color: .red, size: CGSize(width: 366, height: 280))
        }
        controller.registerPreSwitchSnapshotProvider(for: .lower) {
            makeDummySnapshot(color: .green, size: CGSize(width: 367, height: 280))
        }
        controller.registerPostSwitchSnapshotProvider(for: .upper) {
            makeDummySnapshot(color: .orange, size: CGSize(width: 366, height: 280))
        }
        controller.registerPostSwitchSnapshotProvider(for: .lower) {
            makeDummySnapshot(color: .blue, size: CGSize(width: 367, height: 280))
        }

        let initialUpper = engine.upperPanel.period
        controller.performAnimatedSwitch(swipe: .up, engine: engine, velocityY: -650)
        #expect(engine.upperPanel.period != initialUpper)
        #expect(hostView.activeHorizontalStripSpec != nil)

        while controller.canStep(direction: .toLarger, engine: engine) {
            engine.switchPeriodCombo(direction: .toLarger)
        }
        controller.performAnimatedSwitch(swipe: .up, engine: engine, velocityY: -650)
        #expect(hostView.activeHorizontalBoundaryBounceSpec != nil)

        controller.cancelTransition()
        #expect(hostView.activeHorizontalStripSpec == nil)
        #expect(hostView.activeHorizontalBoundaryBounceSpec == nil)
    }

    @MainActor
    private final class RecordingHapticsSink: PeriodSwipeHapticsSink {
        var commits: [PeriodSwipePreset] = []
        var boundaries: [PeriodSwipePreset] = []

        func triggerCommitFeedback(for preset: PeriodSwipePreset) {
            commits.append(preset)
        }

        func triggerBoundaryFeedback(for preset: PeriodSwipePreset) {
            boundaries.append(preset)
        }
    }

    @Test("D1.6.2 Scheme 1 baseline preserves exact 0.165s conveyor animation and stays silent under all multipliers")
    func d162PresetBaselinePreservesExactTimingAndCurve() throws {
        let engine = makeMultiPeriodEngine()
        let controller = PeriodSwipeTransitionController(isReduceMotionEnabled: { false })
        controller.feelConfigProvider = {
            PeriodSwipeFeelConfig(preset: .baseline, speedScale: .ultraSlow17x, hapticsEnabled: true)
        }
        let sink = RecordingHapticsSink()
        controller.hapticsSink = sink

        let hostView = PeriodConveyorHostView(frame: CGRect(x: 0, y: 0, width: 390, height: 540))
        controller.attachHostView(hostView)
        controller.registerPreSwitchSnapshotProvider(for: .upper) {
            makeDummySnapshot(color: .blue, size: CGSize(width: 390, height: 540))
        }
        controller.registerPostSwitchSnapshotProvider(for: .upper) {
            makeDummySnapshot(color: .green, size: CGSize(width: 390, height: 540))
        }
        _ = engine.togglePaneMode(for: .upper)

        controller.performAnimatedSwitch(swipe: .up, engine: engine, velocityY: 0)
        let strip = try #require(hostView.activeStripViewForTesting)
        let anim = try #require(strip.layer.animation(forKey: "periodConveyorSlide") as? CABasicAnimation)
        #expect(!(anim is CASpringAnimation))
        #expect(abs(anim.duration - PeriodSwipeTransitionLayout.defaultDuration) < 1e-6)
        #expect(sink.commits.isEmpty)
        controller.cancelTransition()
    }

    @Test("D1.6.2 Scheme 2 wenhuaSteady slows duration into [0.28, 0.32] and honors 1.35x/1.7x speed multipliers")
    func d162PresetWenhuaSteadyAndSpeedMultipliers() throws {
        let engine = makeMultiPeriodEngine()
        _ = engine.togglePaneMode(for: .upper)
        let hostView = PeriodConveyorHostView(frame: CGRect(x: 0, y: 0, width: 390, height: 540))
        let controller = PeriodSwipeTransitionController(isReduceMotionEnabled: { false })
        controller.attachHostView(hostView)
        controller.registerPreSwitchSnapshotProvider(for: .upper) {
            makeDummySnapshot(color: .blue, size: CGSize(width: 390, height: 540))
        }
        controller.registerPostSwitchSnapshotProvider(for: .upper) {
            makeDummySnapshot(color: .cyan, size: CGSize(width: 390, height: 540))
        }

        controller.feelConfigProvider = {
            PeriodSwipeFeelConfig(preset: .wenhuaSteady, speedScale: .standard1x, hapticsEnabled: true)
        }
        controller.performAnimatedSwitch(swipe: .up, engine: engine, velocityY: 0)
        let dur1x = try #require(hostView.activeStripViewForTesting?.layer.animation(forKey: "periodConveyorSlide") as? CABasicAnimation).duration
        #expect(dur1x >= 0.28 && dur1x <= 0.32)

        controller.feelConfigProvider = {
            PeriodSwipeFeelConfig(preset: .wenhuaSteady, speedScale: .slower135x, hapticsEnabled: true)
        }
        controller.performAnimatedSwitch(swipe: .up, engine: engine, velocityY: 0)
        let dur135x = try #require(hostView.activeStripViewForTesting?.layer.animation(forKey: "periodConveyorSlide") as? CABasicAnimation).duration
        #expect(abs(dur135x - dur1x * 1.35) < 1e-4)

        controller.feelConfigProvider = {
            PeriodSwipeFeelConfig(preset: .wenhuaSteady, speedScale: .ultraSlow17x, hapticsEnabled: true)
        }
        controller.performAnimatedSwitch(swipe: .down, engine: engine, velocityY: 0)
        let dur17x = try #require(hostView.activeStripViewForTesting?.layer.animation(forKey: "periodConveyorSlide") as? CABasicAnimation).duration
        #expect(abs(dur17x - dur1x * 1.70) < 1e-4)
        controller.cancelTransition()
    }

    @Test("D1.6.2 Scheme 3 dampedSpring mounts CASpringAnimation within [0.35, 0.45] settling window")
    func d162PresetDampedSpringUsesCASpringAnimation() throws {
        let engine = makeMultiPeriodEngine()
        _ = engine.togglePaneMode(for: .upper)
        let hostView = PeriodConveyorHostView(frame: CGRect(x: 0, y: 0, width: 390, height: 540))
        let controller = PeriodSwipeTransitionController(isReduceMotionEnabled: { false })
        controller.feelConfigProvider = {
            PeriodSwipeFeelConfig(preset: .dampedSpring, speedScale: .standard1x, hapticsEnabled: true)
        }
        controller.attachHostView(hostView)
        controller.registerPreSwitchSnapshotProvider(for: .upper) {
            makeDummySnapshot(color: .orange, size: CGSize(width: 390, height: 540))
        }
        controller.registerPostSwitchSnapshotProvider(for: .upper) {
            makeDummySnapshot(color: .purple, size: CGSize(width: 390, height: 540))
        }

        controller.performAnimatedSwitch(swipe: .up, engine: engine, velocityY: -750)
        let strip = try #require(hostView.activeStripViewForTesting)
        let baseAnim = try #require(strip.layer.animation(forKey: "periodConveyorSlide") as? CABasicAnimation)
        let springAnim = try #require(baseAnim as? CASpringAnimation)
        #expect(springAnim.mass == 1.0)
        #expect(springAnim.settlingDuration >= 0.35 && springAnim.settlingDuration <= 0.45)
        controller.cancelTransition()
    }

    @Test("D1.6.2 Scheme 5 parallaxLayered builds separate outgoing dim scrim and incoming hairline edge")
    func d162PresetParallaxLayeredBuildsDimScrimAndEdge() throws {
        let engine = makeMultiPeriodEngine()
        _ = engine.togglePaneMode(for: .upper)
        let hostView = PeriodConveyorHostView(frame: CGRect(x: 0, y: 0, width: 390, height: 540))
        let controller = PeriodSwipeTransitionController(isReduceMotionEnabled: { false })
        controller.feelConfigProvider = {
            PeriodSwipeFeelConfig(preset: .parallaxLayered, speedScale: .standard1x, hapticsEnabled: true)
        }
        controller.attachHostView(hostView)
        controller.registerPreSwitchSnapshotProvider(for: .upper) {
            makeDummySnapshot(color: .red, size: CGSize(width: 390, height: 540))
        }
        controller.registerPostSwitchSnapshotProvider(for: .upper) {
            makeDummySnapshot(color: .green, size: CGSize(width: 390, height: 540))
        }

        controller.performAnimatedSwitch(swipe: .up, engine: engine, velocityY: -500)
        let strip = try #require(hostView.activeStripViewForTesting)
        #expect(hostView.activeParallaxOutgoingViewForTesting != nil)
        let scrim = try #require(hostView.activeParallaxDimScrimForTesting)
        let dimAnim = try #require(scrim.layer.animation(forKey: "parallaxDimFade") as? CABasicAnimation)
        #expect(abs((dimAnim.toValue as? CGFloat ?? 0) - 0.22) < 1e-5)
        #expect(hostView.activeParallaxIncomingViewForTesting != nil)
        #expect(strip.subviews.count == 2)
        controller.cancelTransition()
    }

    @Test("D1.6.2 Scheme 4 interactiveDrag tracks live offset with zero @Observable invalidation, handles reversal, boundary rubber-band, commit and cancel")
    func d162InteractiveDragLiveOffsetReversalBoundaryRubberBandAndCancel() throws {
        let engine = makeMultiPeriodEngine() // upper=.m15, lower=.m60, order=[m3,m15,m60,daily]
        let hostView = PeriodConveyorHostView(frame: CGRect(x: 0, y: 0, width: 390, height: 601))
        let controller = PeriodSwipeTransitionController(isReduceMotionEnabled: { false })
        controller.feelConfigProvider = {
            PeriodSwipeFeelConfig(preset: .interactiveDrag, speedScale: .standard1x, hapticsEnabled: true)
        }
        let sink = RecordingHapticsSink()
        controller.hapticsSink = sink
        controller.attachHostView(hostView)

        controller.registerPreSwitchSnapshotProvider(for: .upper) {
            makeDummySnapshot(color: .blue, size: CGSize(width: 390, height: 300))
        }
        controller.registerPreSwitchSnapshotProvider(for: .lower) {
            makeDummySnapshot(color: .gray, size: CGSize(width: 390, height: 300))
        }
        var previewCaptures = 0
        controller.registerPreviewSnapshotProvider(for: .upper) { _ in
            previewCaptures += 1
            return makeDummySnapshot(color: .orange, size: CGSize(width: 390, height: 300))
        }
        controller.registerPreviewSnapshotProvider(for: .lower) { _ in
            previewCaptures += 1
            return makeDummySnapshot(color: .green, size: CGSize(width: 390, height: 300))
        }
        controller.registerPostSwitchSnapshotProvider(for: .upper) {
            makeDummySnapshot(color: .orange, size: CGSize(width: 390, height: 300))
        }
        controller.registerPostSwitchSnapshotProvider(for: .lower) {
            makeDummySnapshot(color: .green, size: CGSize(width: 390, height: 300))
        }

        let obsFlag = FlagBox()
        withObservationTracking {
            _ = controller.canStep(direction: .toLarger, engine: engine)
        } onChange: {
            obsFlag.trigger()
        }

        // 1) Live .updated tracks translationY without changing engine period yet.
        controller.handleVerticalDragEmission(.updated(translationY: -90, velocityY: -220), engine: engine)
        #expect(engine.upperPanel.period == .m15)
        let activeStrip = try #require(hostView.activeStripViewForTesting)
        #expect(abs(activeStrip.layer.affineTransform().ty - (-90)) < 1e-5)
        #expect(obsFlag.isTriggered == false)
        #expect(previewCaptures == 2)

        // 2) Reverse direction mid-drag to positive (+80): seamless swap, still no duplicate captures on cached return!
        controller.handleVerticalDragEmission(.updated(translationY: 80, velocityY: 200), engine: engine)
        let reversedStrip = try #require(hostView.activeStripViewForTesting)
        #expect(abs(reversedStrip.layer.affineTransform().ty - 80) < 1e-5)
        #expect(engine.upperPanel.period == .m15)

        // 3) Drag back up cleanly to commit on .ended (-220pt > 28% of 601pt) -> commits period change!
        controller.handleVerticalDragEmission(.updated(translationY: -220, velocityY: -450), engine: engine)
        controller.handleVerticalDragEmission(.ended(translationY: -220, velocityY: -450), engine: engine)
        #expect(engine.upperPanel.period == .m60)
        #expect(engine.lowerPanel.period == .daily)
        #expect(sink.commits == [.interactiveDrag])
        controller.completeTransition(forToken: controller.generation)
        #expect(hostView.subviews.isEmpty)

        // 4) At upper boundary (m60/daily cannot swipe .up/.toLarger), drag up produces damped rubber-band offset (< 30% height) and NEVER commits.
        controller.handleVerticalDragEmission(.updated(translationY: -400, velocityY: -1200), engine: engine)
        let boundaryStrip = try #require(hostView.activeStripViewForTesting)
        let boundaryTy = boundaryStrip.layer.affineTransform().ty
        #expect(boundaryTy < 0 && abs(boundaryTy) < 601 * 0.30)
        #expect(sink.boundaries == [.interactiveDrag])
        controller.handleVerticalDragEmission(.ended(translationY: -400, velocityY: -1200), engine: engine)
        #expect(engine.upperPanel.period == .m60) // stayed at boundary!
        controller.completeTransition(forToken: controller.generation)

        // 5) Cancel emission mid-drag cleans up immediately without switching period or triggering @Observable.
        let cancelObsFlag = FlagBox()
        withObservationTracking {
            _ = controller.canStep(direction: .toSmaller, engine: engine)
        } onChange: {
            cancelObsFlag.trigger()
        }
        controller.handleVerticalDragEmission(.updated(translationY: 70, velocityY: 100), engine: engine)
        #expect(hostView.activeStripViewForTesting != nil)
        controller.handleVerticalDragEmission(.cancelled, engine: engine)
        #expect(engine.upperPanel.period == .m60)
        #expect(hostView.subviews.isEmpty)
        #expect(cancelObsFlag.isTriggered == false)
    }

    @Test("D1.6.2 supports all 4 layout permutations and preserves token safety under rapid interrupts")
    func d162AllFourLayoutsAndRapidInterruptSafety() throws {
        for (axis, makeSingle, preset) in [
            (DualPaneLayoutAxis.vertical, false, PeriodSwipePreset.wenhuaSteady),
            (.vertical, true, .wenhuaSteady),
            (.horizontal, false, .wenhuaSteady),
            (.horizontal, true, .parallaxLayered)
        ] {
            let engine = makeMultiPeriodEngine()
            if makeSingle {
                _ = engine.togglePaneMode(for: .upper)
            }
            let hostView = PeriodConveyorHostView(
                frame: axis == .horizontal
                    ? CGRect(x: 0, y: 0, width: 734, height: 280)
                    : CGRect(x: 0, y: 0, width: 390, height: 601)
            )
            let controller = PeriodSwipeTransitionController(isReduceMotionEnabled: { false })
            controller.dualPaneAxis = axis
            controller.feelConfigProvider = {
                PeriodSwipeFeelConfig(preset: preset, speedScale: .standard1x, hapticsEnabled: false)
            }
            controller.attachHostView(hostView)
            let sz: CGSize = if makeSingle {
                hostView.bounds.size
            } else if axis == .horizontal {
                CGSize(width: 366, height: 280)
            } else {
                CGSize(width: 390, height: 300)
            }
            var preCaptures = 0
            controller.registerPreSwitchSnapshotProvider(for: .upper) {
                preCaptures += 1
                return makeDummySnapshot(color: .red, size: sz)
            }
            controller.registerPreSwitchSnapshotProvider(for: .lower) {
                preCaptures += 1
                return makeDummySnapshot(color: .blue, size: sz)
            }
            controller.registerPostSwitchSnapshotProvider(for: .upper) { makeDummySnapshot(color: .green, size: sz) }
            controller.registerPostSwitchSnapshotProvider(for: .lower) { makeDummySnapshot(color: .orange, size: sz) }

            controller.performAnimatedSwitch(swipe: .up, engine: engine, velocityY: -600)
            let expectedInitialPre = (axis == .horizontal && !makeSingle) ? 2 : 1
            #expect(preCaptures == expectedInitialPre)
            let t1 = controller.generation
            let firstStrip = try #require(hostView.activeStripViewForTesting)

            // Rapid consecutive interrupt while firstStrip is in flight captures activeStrip presentation instead of re-reading settled preSwitchProviders.
            controller.performAnimatedSwitch(swipe: .down, engine: engine, velocityY: 600)
            #expect(preCaptures == expectedInitialPre)
            let t2 = controller.generation
            #expect(t2 > t1)
            #expect(hostView.subviews.count == 1)
            let secondStrip = try #require(hostView.activeStripViewForTesting)
            #expect(secondStrip !== firstStrip)
            controller.completeTransition(forToken: t1) // stale token ignored
            #expect(hostView.subviews.count == 1)
            controller.completeTransition(forToken: t2) // active completes atomically
            #expect(hostView.subviews.isEmpty)
        }
    }

    @Test("D1.6.2 haptics gate triggers non-baseline commits/boundaries and mutes baseline or disabled toggle")
    func d162HapticsGatingRespectsBaselineAndToggle() {
        let engine = makeMultiPeriodEngine() // upper=.m15, lower=.m60
        _ = engine.togglePaneMode(for: .upper)
        let hostView = PeriodConveyorHostView(frame: CGRect(x: 0, y: 0, width: 390, height: 540))
        let controller = PeriodSwipeTransitionController(isReduceMotionEnabled: { false })
        let sink = RecordingHapticsSink()
        controller.hapticsSink = sink
        controller.attachHostView(hostView)
        let sz = CGSize(width: 390, height: 540)
        controller.registerPreSwitchSnapshotProvider(for: .upper) { makeDummySnapshot(color: .red, size: sz) }
        controller.registerPostSwitchSnapshotProvider(for: .upper) { makeDummySnapshot(color: .blue, size: sz) }

        // Enabled non-baseline: commit fires haptics; disabled toggle mutes.
        controller.feelConfigProvider = {
            PeriodSwipeFeelConfig(preset: .parallaxLayered, speedScale: .standard1x, hapticsEnabled: true)
        }
        controller.performAnimatedSwitch(swipe: .up, engine: engine) // m15 -> m60
        #expect(sink.commits == [.parallaxLayered])

        controller.feelConfigProvider = {
            PeriodSwipeFeelConfig(preset: .parallaxLayered, speedScale: .standard1x, hapticsEnabled: false)
        }
        controller.performAnimatedSwitch(swipe: .up, engine: engine) // m60 -> daily
        #expect(sink.commits.count == 1)

        // Boundary bounce with enabled haptics triggers boundary haptic; baseline stays silent.
        controller.feelConfigProvider = {
            PeriodSwipeFeelConfig(preset: .dampedSpring, speedScale: .standard1x, hapticsEnabled: true)
        }
        controller.performAnimatedSwitch(swipe: .up, engine: engine) // at daily boundary
        #expect(sink.boundaries == [.dampedSpring])

        controller.feelConfigProvider = {
            PeriodSwipeFeelConfig(preset: .baseline, speedScale: .standard1x, hapticsEnabled: true)
        }
        controller.performAnimatedSwitch(swipe: .down, engine: engine) // baseline commit muted
        controller.performAnimatedSwitch(swipe: .up, engine: engine)
        controller.performAnimatedSwitch(swipe: .up, engine: engine) // baseline boundary muted
        #expect(sink.commits.count == 1)
        #expect(sink.boundaries.count == 1)
        controller.cancelTransition()
    }

    @Test("D1.6.2 PeriodSwipeLabSection renders in editMode Form and reflects live UserDefaults updates")
    func d162LabSectionRendersAndUpdatesUserDefaultsImmediately() {
        let suiteName = "com.klinetrainer.tests.d162.lab.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        #expect(PeriodSwipeLabPreferences.currentConfig(userDefaults: defaults) == .defaultConfig)

        let host = UIHostingController(
            rootView: Form {
                PeriodSwipeLabSection(userDefaults: defaults)
            }
            .environment(\.editMode, .constant(.active))
        )
        host.view.frame = CGRect(x: 0, y: 0, width: 390, height: 640)
        host.view.layoutIfNeeded()
        #expect(host.view.bounds.width == 390)
        #expect(host.view.bounds.height == 640)

        let updated = PeriodSwipeFeelConfig(
            preset: .interactiveDrag,
            speedScale: .ultraSlow17x,
            hapticsEnabled: false,
            horizontalInertia: .baseline
        )
        PeriodSwipeLabPreferences.save(updated, userDefaults: defaults)
        host.rootView = Form {
            PeriodSwipeLabSection(userDefaults: defaults)
        }
        .environment(\.editMode, .constant(.active))
        host.view.layoutIfNeeded()

        #expect(PeriodSwipeLabPreferences.currentConfig(userDefaults: defaults) == updated)
        #expect(PeriodSwipeLabPreferences.isInteractiveDragEnabled(userDefaults: defaults) == true)
        #expect(PeriodSwipeLabPreferences.currentHorizontalFriction(userDefaults: defaults) == 0.94)
    }

    @Test("D1.6.2 d162BackdropMatchesSystemBackgroundLightDarkNoFlash: dark and light backdrops equal UIColor.systemBackground")
    func d162BackdropMatchesSystemBackgroundLightDarkNoFlash() throws {
        let hostView = PeriodConveyorHostView(frame: CGRect(x: 0, y: 0, width: 320, height: 240))
        let kline = KLineView(frame: CGRect(x: 0, y: 0, width: 120, height: 120))

        func rgba(_ color: UIColor, traits: UITraitCollection) -> (CGFloat, CGFloat, CGFloat, CGFloat) {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            color.resolvedColor(with: traits).getRed(&r, green: &g, blue: &b, alpha: &a)
            return (r, g, b, a)
        }

        for style in [UIUserInterfaceStyle.dark, UIUserInterfaceStyle.light] {
            let traits = UITraitCollection(traitsFrom: [
                UITraitCollection(userInterfaceStyle: style),
                UITraitCollection(displayScale: 2)
            ])
            hostView.overrideUserInterfaceStyle = style
            kline.overrideUserInterfaceStyle = style

            let expected = rgba(.systemBackground, traits: traits)
            let actualHost = rgba(hostView.resolvedBackdropColorForTesting, traits: traits)
            #expect(abs(actualHost.0 - expected.0) < 0.01)
            #expect(abs(actualHost.1 - expected.1) < 0.01)
            #expect(abs(actualHost.2 - expected.2) < 0.01)

            // Also verify rasterizeKLineView top-left backdrop pixel matches systemBackground.
            let img = try #require(ChartContainerView.Coordinator.rasterizeKLineView(kline, traitCollection: traits, forceRedraw: true))
            let cg = try #require(img.cgImage)
            var pixel: [UInt8] = [0, 0, 0, 0]
            let cs = CGColorSpaceCreateDeviceRGB()
            let ctx = try #require(CGContext(
                data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            let rPx = CGFloat(pixel[0]) / 255.0
            let gPx = CGFloat(pixel[1]) / 255.0
            let bPx = CGFloat(pixel[2]) / 255.0
            #expect(abs(rPx - expected.0) < 0.03)
            #expect(abs(gPx - expected.1) < 0.03)
            #expect(abs(bPx - expected.2) < 0.03)
        }
    }

    @Test("D1.6.2 d162WenhuaReplicaMidStrokeArbiterFiresOnceBeforeEnded: ChartGestureArbiter emits on changed")
    func d162WenhuaReplicaMidStrokeArbiterFiresOnceBeforeEnded() {
        let arbiter = ChartGestureArbiter()
        arbiter.isInteractiveVerticalDragEnabled = { false }
        arbiter.isMidStrokeVerticalSwipeEnabled = { true }

        var swipes: [SwipeDirection] = []
        arbiter.onVerticalSwipe = { swipes.append($0) }

        arbiter.handleSinglePanForTesting(
            phase: .began, location: CGPoint(x: 120, y: 200),
            translation: CGPoint(x: 0, y: -12), velocityX: 0, velocityY: -200
        )
        #expect(swipes.isEmpty)

        arbiter.handleSinglePanForTesting(
            phase: .changed, location: CGPoint(x: 120, y: 158),
            translation: CGPoint(x: 0, y: -42), velocityX: 0, velocityY: -450
        )
        #expect(swipes == [.up])

        arbiter.handleSinglePanForTesting(
            phase: .ended, location: CGPoint(x: 120, y: 120),
            translation: CGPoint(x: 0, y: -80), velocityX: 0, velocityY: -500
        )
        #expect(swipes == [.up])
    }

    @Test("D1.6.2 d162HorizontalBoundaryHapticsObeysSingleMasterToggle: fires with baseline preset and respects cooldown")
    func d162HorizontalBoundaryHapticsObeysSingleMasterToggle() {
        let suiteName = "com.klinetrainer.tests.d162.hhaptics.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let dispatcher = ChartBoundaryHapticsDispatcher()
        var fireCount = 0

        // Even with vertical .baseline preset, master haptics toggle enabled allows horizontal edge haptics.
        PeriodSwipeLabPreferences.save(
            PeriodSwipeFeelConfig(preset: .baseline, speedScale: .standard1x, hapticsEnabled: true, horizontalInertia: .wenhuaSilky),
            userDefaults: defaults
        )
        dispatcher.triggerHorizontalBoundaryIfEnabled(userDefaults: defaults, now: 10.00) { fireCount += 1 }
        dispatcher.triggerHorizontalBoundaryIfEnabled(userDefaults: defaults, now: 10.05) { fireCount += 1 } // cooldown blocks
        dispatcher.triggerHorizontalBoundaryIfEnabled(userDefaults: defaults, now: 10.20) { fireCount += 1 } // fires again
        #expect(fireCount == 2)

        PeriodSwipeLabPreferences.save(
            PeriodSwipeFeelConfig(preset: .wenhuaReplica, speedScale: .standard1x, hapticsEnabled: false, horizontalInertia: .baseline),
            userDefaults: defaults
        )
        dispatcher.triggerHorizontalBoundaryIfEnabled(userDefaults: defaults, now: 11.00) { fireCount += 1 }
        #expect(fireCount == 2)
    }
}
#endif
