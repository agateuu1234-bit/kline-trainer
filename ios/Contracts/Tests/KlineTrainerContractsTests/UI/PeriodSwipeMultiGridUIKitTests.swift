#if canImport(UIKit)
import CoreGraphics
import Foundation
import Testing
import UIKit
@testable import KlineTrainerContracts

@Suite("WP-A6 Multi-Grid PeriodSwipeTransitionController UIKit Tests")
@MainActor
struct PeriodSwipeMultiGridUIKitTests {

    private final class SpyHapticsSink: PeriodSwipeHapticsSink {
        var commitCount = 0
        var boundaryCount = 0
        func triggerCommitFeedback(for preset: PeriodSwipePreset) { commitCount += 1 }
        func triggerBoundaryFeedback(for preset: PeriodSwipePreset) { boundaryCount += 1 }
    }

    private func makeDummySnapshot(
        color: UIColor = .systemBlue,
        size: CGSize = CGSize(width: 390, height: 260)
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

    private func makeFull9PeriodEngine(
        template: MultiGridTemplate = .grid2x2,
        startIndex: Int = 0
    ) -> TrainingEngine {
        func candle(_ p: Period, idx: Int) -> KLineCandle {
            KLineCandle(
                period: p,
                datetime: 1_700_000_000 + Int64(idx) * 3600,
                open: 100,
                high: 103,
                low: 97,
                close: 100 + Double(idx % 5),
                volume: 1000,
                amount: nil,
                ma66: nil,
                bollUpper: nil,
                bollMid: nil,
                bollLower: nil,
                macdDiff: nil,
                macdDea: nil,
                macdBar: nil,
                globalIndex: p == .m1 ? idx : nil,
                endGlobalIndex: idx
            )
        }
        let allPeriods = PeriodPaneConfig.allPeriodsSmallToLarge
        var dict: [Period: [KLineCandle]] = [:]
        for p in allPeriods {
            dict[p] = (0..<40).map { candle(p, idx: $0) }
        }
        let fees = FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true)
        return TrainingEngine(
            flow: NormalFlow(fees: fees, maxTick: 39),
            allCandles: dict,
            maxTick: 39,
            initialTick: 20,
            initialCapital: 100_000,
            initialCashBalance: 100_000,
            initialSessionPeriodOrder: allPeriods,
            initialPaneMode: .multiGrid(template),
            initialActivePanel: .upper,
            initialSinglePaneReturnSide: .lower,
            initialMultiGridConfig: MultiGridLayoutConfig(portraitTemplate: template, landscapeTemplate: template),
            initialMultiGridWindowStartIndex: startIndex
        )
    }

    private func registerAllProviders(
        controller: PeriodSwipeTransitionController,
        panels: [PanelId],
        cellSize: CGSize = CGSize(width: 390, height: 260)
    ) {
        let colors: [UIColor] = [.systemBlue, .systemGreen, .systemOrange, .systemPurple, .systemRed, .systemTeal, .systemPink, .systemIndigo, .systemBrown]
        for (idx, panel) in panels.enumerated() {
            let color = colors[idx % colors.count]
            controller.registerPreSwitchSnapshotProvider(for: panel) {
                self.makeDummySnapshot(color: color, size: cellSize)
            }
            controller.registerPostSwitchSnapshotProvider(for: panel) {
                self.makeDummySnapshot(color: color, size: cellSize)
            }
            controller.registerPreviewSnapshotProvider(for: panel) { _ in
                self.makeDummySnapshot(color: color, size: cellSize)
            }
        }
    }

    @Test("Multi-grid 2x2 vertical swipe executes animations for all 6 presets & 3 speed scales without cancel fallback")
    func multiGrid2x2AnimatedSwitchAllPresetsAndScales() {
        for preset in PeriodSwipePreset.allCases {
            for scale in PeriodSwipeSpeedScale.allCases {
                let engine = makeFull9PeriodEngine(template: .grid2x2, startIndex: 0)
                let feel = PeriodSwipeFeelConfig(preset: preset, speedScale: scale, hapticsEnabled: true, horizontalInertia: .wenhuaSilky)
                let haptics = SpyHapticsSink()
                let controller = PeriodSwipeTransitionController(isReduceMotionEnabled: { false })
                controller.feelConfigProvider = { feel }
                controller.hapticsSink = haptics
                let host = PeriodConveyorHostView(frame: CGRect(x: 0, y: 0, width: 1000, height: 700))
                controller.attachHostView(host)
                registerAllProviders(controller: controller, panels: MultiGridTemplate.grid2x2.panelIds)

                controller.performAnimatedSwitch(swipe: .up, engine: engine, velocityY: -400)
                #expect(engine.multiGridWindowStartIndex == 1)
                #expect(controller.activeStripSpec != nil)
                #expect(controller.isAnimating == true)
                #expect(host.activeStripViewForTesting != nil)
                let expectedCommitHaptics = (preset == .baseline) ? 0 : 1
                #expect(haptics.commitCount == expectedCommitHaptics)

                controller.completeTransition(forToken: controller.generation)
                controller.detachHostView(host)
            }
        }
    }

    @Test("Multi-grid boundary bounce executes on 3x3 full window and 2x2 edges instead of cancelTransition")
    func multiGridBoundaryBounceExecutes() {
        // 3x3 with 9 periods has no room to shift window in either direction -> both directions bounce
        for swipe in [SwipeDirection.up, .down] {
            let engine = makeFull9PeriodEngine(template: .grid3x3, startIndex: 0)
            let controller = PeriodSwipeTransitionController(isReduceMotionEnabled: { false })
            let haptics = SpyHapticsSink()
            controller.feelConfigProvider = {
                PeriodSwipeFeelConfig(preset: .wenhuaSteady, speedScale: .ultraSlow17x, hapticsEnabled: true, horizontalInertia: .wenhuaSilky)
            }
            controller.hapticsSink = haptics
            let host = PeriodConveyorHostView(frame: CGRect(x: 0, y: 0, width: 1200, height: 810))
            controller.attachHostView(host)
            registerAllProviders(controller: controller, panels: MultiGridTemplate.grid3x3.panelIds, cellSize: CGSize(width: 400, height: 270))

            controller.performAnimatedSwitch(swipe: swipe, engine: engine, velocityY: 0)
            #expect(engine.multiGridWindowStartIndex == 0)
            #expect(controller.activeBoundaryBounceSpec != nil)
            #expect(controller.activeStripSpec == nil)
            #expect(controller.isAnimating == true)
            #expect(haptics.boundaryCount == 1)

            controller.completeTransition(forToken: controller.generation)
            controller.detachHostView(host)
        }
    }

    @Test("Multi-grid interactive drag mounts preview strip, commits cleanly, and supports cancel rollback")
    func multiGridInteractiveDragCommitAndCancel() {
        // Commit path on 2x3
        let engine = makeFull9PeriodEngine(template: .grid2x3, startIndex: 0)
        let controller = PeriodSwipeTransitionController(isReduceMotionEnabled: { false })
        controller.feelConfigProvider = {
            PeriodSwipeFeelConfig(preset: .interactiveDrag, speedScale: .slower135x, hapticsEnabled: true, horizontalInertia: .wenhuaSilky)
        }
        let host = PeriodConveyorHostView(frame: CGRect(x: 0, y: 0, width: 1200, height: 810))
        controller.attachHostView(host)
        registerAllProviders(controller: controller, panels: MultiGridTemplate.grid2x3.panelIds, cellSize: CGSize(width: 400, height: 405))

        controller.handleVerticalDragEmission(.updated(translationY: -220, velocityY: -500), engine: engine)
        #expect(controller.activeStripSpec != nil)
        #expect(host.activeStripViewForTesting != nil)

        controller.handleVerticalDragEmission(.ended(translationY: -240, velocityY: -700), engine: engine)
        #expect(engine.multiGridWindowStartIndex == 1)
        #expect(controller.isAnimating == true)
        controller.completeTransition(forToken: controller.generation)

        // Cancel rollback path
        controller.handleVerticalDragEmission(.updated(translationY: 180, velocityY: 200), engine: engine)
        #expect(controller.activeStripSpec != nil)
        controller.handleVerticalDragEmission(.cancelled, engine: engine)
        #expect(engine.multiGridWindowStartIndex == 1)
        #expect(controller.activeStripSpec == nil)
        controller.detachHostView(host)
    }

    @Test("Multi-grid rapid consecutive swipes chain in-flight snapshots and zoomed .single(.cell4) animates cleanly")
    func multiGridMidFlightChainingAndZoomedCell4Swipe() {
        let engine = makeFull9PeriodEngine(template: .grid2x3, startIndex: 0)
        let controller = PeriodSwipeTransitionController(isReduceMotionEnabled: { false })
        controller.feelConfigProvider = {
            PeriodSwipeFeelConfig(preset: .wenhuaReplica, speedScale: .standard1x, hapticsEnabled: true, horizontalInertia: .wenhuaSilky)
        }
        let host = PeriodConveyorHostView(frame: CGRect(x: 0, y: 0, width: 1000, height: 700))
        controller.attachHostView(host)
        registerAllProviders(controller: controller, panels: MultiGridTemplate.grid2x3.panelIds)

        // 1st swipe up -> startIndex 1 while in flight
        controller.performAnimatedSwitch(swipe: .up, engine: engine)
        #expect(engine.multiGridWindowStartIndex == 1)
        let firstGeneration = controller.generation
        #expect(host.activeStripViewForTesting != nil)

        // Rapid 2nd swipe up before completion -> chains in-flight snapshot -> startIndex 2
        controller.performAnimatedSwitch(swipe: .up, engine: engine)
        #expect(engine.multiGridWindowStartIndex == 2)
        #expect(controller.generation > firstGeneration)
        #expect(controller.activeStripSpec != nil)
        controller.completeTransition(forToken: controller.generation)

        // Zoom .cell4 -> .single(.cell4) swipe animates cleanly instead of failing height == 0
        _ = engine.togglePaneMode(for: .cell4)
        #expect(engine.paneMode == .single(.cell4))
        let beforeCell4 = engine.period(of: .cell4)
        controller.performAnimatedSwitch(swipe: .up, engine: engine)
        #expect(engine.period(of: .cell4) != beforeCell4)
        #expect(controller.activeStripSpec != nil)
        #expect(controller.isAnimating == true)
        controller.completeTransition(forToken: controller.generation)
        controller.detachHostView(host)
    }
}
#endif
