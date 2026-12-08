// ios/Contracts/Sources/KlineTrainerContracts/UI/PeriodSwipeTransitionController.swift
// B2.6.1 §1.4: 多周期竖滑跟手偏移 + 退出快照传送带动画控制器

#if canImport(UIKit)
import Foundation
import Observation
import SwiftUI
import UIKit

@Observable
@MainActor
public final class PeriodSwipeTransitionController {
    public private(set) var liveOffsetY: CGFloat = 0
    public private(set) var exitingSnapshot: UIImage?
    public private(set) var exitingSnapshotHeight: CGFloat = 0
    public private(set) var exitingOffsetY: CGFloat = 0

    @ObservationIgnored internal private(set) var lastDragOffsetY: CGFloat = 0
    @ObservationIgnored internal private(set) var generation: UInt64 = 0
    @ObservationIgnored private var snapshotProviders: [PanelId: () -> UIImage?] = [:]
    @ObservationIgnored private let isReduceMotionEnabled: @MainActor () -> Bool
    @ObservationIgnored private var isDraggingVertical = false

    public init(isReduceMotionEnabled: @escaping @MainActor () -> Bool = { UIAccessibility.isReduceMotionEnabled }) {
        self.isReduceMotionEnabled = isReduceMotionEnabled
    }

    public func registerSnapshotProvider(for panel: PanelId, provider: @escaping () -> UIImage?) {
        snapshotProviders[panel] = provider
    }

    public func unregisterSnapshotProvider(for panel: PanelId) {
        snapshotProviders.removeValue(forKey: panel)
    }

    public func cancelTransition() {
        generation &+= 1
        lastDragOffsetY = 0
        isDraggingVertical = false
        if liveOffsetY != 0 { liveOffsetY = 0 }
        if exitingSnapshot != nil { exitingSnapshot = nil }
        if exitingSnapshotHeight != 0 { exitingSnapshotHeight = 0 }
        if exitingOffsetY != 0 { exitingOffsetY = 0 }
    }

    public func canStep(direction: PeriodDirection, engine: TrainingEngine) -> Bool {
        switch engine.paneMode {
        case .dual:
            return SessionPeriodPlanner.stepDual(
                currentUpper: engine.upperPanel.period,
                currentLower: engine.lowerPanel.period,
                direction: direction,
                order: engine.sessionPeriodOrder,
                allCandles: engine.allCandles
            ) != nil
        case .single(let visible):
            let current = (visible == .upper) ? engine.upperPanel.period : engine.lowerPanel.period
            return SessionPeriodPlanner.stepSingle(
                current: current,
                direction: direction,
                order: engine.sessionPeriodOrder,
                allCandles: engine.allCandles
            ) != nil
        }
    }

    public func updateDrag(
        translationY: CGFloat,
        phase: GesturePhase,
        engine: TrainingEngine,
        panelHeight: CGFloat
    ) {
        if isReduceMotionEnabled() {
            isDraggingVertical = false
            lastDragOffsetY = 0
            if liveOffsetY != 0 { liveOffsetY = 0 }
            return
        }
        switch phase {
        case .began:
            if exitingSnapshot != nil || liveOffsetY != 0 {
                cancelTransition()
            }
            isDraggingVertical = true
            applyDampedDrag(translationY: translationY, engine: engine, panelHeight: panelHeight)
        case .changed:
            if !isDraggingVertical {
                if exitingSnapshot != nil || liveOffsetY != 0 {
                    cancelTransition()
                }
                isDraggingVertical = true
            }
            applyDampedDrag(translationY: translationY, engine: engine, panelHeight: panelHeight)
        case .ended, .cancelled:
            isDraggingVertical = false
            lastDragOffsetY = 0
            if liveOffsetY != 0 {
                withAnimation(.spring(response: 0.22, dampingFraction: 0.88)) {
                    self.liveOffsetY = 0
                }
            }
        }
    }

    public func performAnimatedSwitch(
        swipe: SwipeDirection,
        engine: TrainingEngine,
        panelHeight: CGFloat,
        dividerHeight: CGFloat
    ) {
        isDraggingVertical = false
        let dir = periodDirection(for: swipe)
        guard canStep(direction: dir, engine: engine) else {
            lastDragOffsetY = 0
            if isReduceMotionEnabled() {
                liveOffsetY = 0
            } else {
                withAnimation(.spring(response: 0.22, dampingFraction: 0.88)) {
                    self.liveOffsetY = 0
                }
            }
            engine.switchPeriodCombo(direction: dir)
            return
        }

        let exitingPanel: PanelId
        switch (engine.paneMode, swipe) {
        case (.dual, .up):
            exitingPanel = .upper
        case (.dual, .down):
            exitingPanel = .lower
        case (.single(let visible), _):
            exitingPanel = visible
        }

        let snapshot = snapshotProviders[exitingPanel]?()
        let dragOffset = lastDragOffsetY
        let before = (engine.upperPanel.period, engine.lowerPanel.period)
        let mode = engine.paneMode
        lastDragOffsetY = 0

        engine.switchPeriodCombo(direction: dir)

        let changed = (engine.upperPanel.period, engine.lowerPanel.period) != before
        guard changed,
              let snapshot,
              let plan = PeriodSwipeTransitionLayout.makeTransitionPlan(
                  paneMode: mode,
                  swipe: swipe,
                  currentDragOffsetY: dragOffset,
                  panelHeight: panelHeight,
                  dividerHeight: dividerHeight,
                  reduceMotion: isReduceMotionEnabled()
              ) else {
            cancelTransition()
            return
        }

        exitingSnapshot = snapshot
        exitingSnapshotHeight = panelHeight
        liveOffsetY = plan.liveStartOffsetY
        exitingOffsetY = plan.exitingStartOffsetY
        generation &+= 1
        let token = generation

        DispatchQueue.main.async { [weak self] in
            guard let self, self.generation == token else { return }
            withAnimation(.timingCurve(0.22, 1.0, 0.36, 1.0, duration: plan.duration)) {
                self.liveOffsetY = 0
                self.exitingOffsetY = plan.exitingEndOffsetY
            } completion: { [weak self] in
                Task { @MainActor [weak self] in
                    self?.completeTransition(forToken: token)
                }
            }
        }
    }

    internal func completeTransition(forToken token: UInt64) {
        guard generation == token else { return }
        exitingSnapshot = nil
        exitingSnapshotHeight = 0
        exitingOffsetY = 0
    }

    private func applyDampedDrag(translationY: CGFloat, engine: TrainingEngine, panelHeight: CGFloat) {
        let dir: PeriodDirection = translationY < 0 ? .toLarger : .toSmaller
        let canSwitch = canStep(direction: dir, engine: engine)
        let offset = PeriodSwipeTransitionLayout.dampedDragOffset(
            rawTranslationY: translationY,
            canSwitchInDirection: canSwitch,
            panelHeight: panelHeight
        )
        liveOffsetY = offset
        lastDragOffsetY = offset
    }
}
#endif
