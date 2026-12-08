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
    public private(set) var incomingSnapshot: UIImage?
    public private(set) var incomingSnapshotHeight: CGFloat = 0
    public private(set) var incomingBaseOffsetY: CGFloat = 0
    public private(set) var incomingDirection: PeriodDirection?

    @ObservationIgnored internal private(set) var lastDragOffsetY: CGFloat = 0
    @ObservationIgnored internal private(set) var generation: UInt64 = 0
    @ObservationIgnored private var snapshotProviders: [PanelId: () -> UIImage?] = [:]
    @ObservationIgnored private var incomingPreviewProviders: [PanelId: (Period, PanelId) -> UIImage?] = [:]
    @ObservationIgnored private let isReduceMotionEnabled: @MainActor () -> Bool
    @ObservationIgnored private var isDraggingVertical = false
    @ObservationIgnored private var cachedIncomingDirection: PeriodDirection?

    private static let settleAnimationCurve = Animation.timingCurve(0.20, 0.90, 0.30, 1.0, duration: 0.18)

    public init(isReduceMotionEnabled: @escaping @MainActor () -> Bool = { UIAccessibility.isReduceMotionEnabled }) {
        self.isReduceMotionEnabled = isReduceMotionEnabled
    }

    public func registerSnapshotProvider(for panel: PanelId, provider: @escaping () -> UIImage?) {
        snapshotProviders[panel] = provider
    }

    public func unregisterSnapshotProvider(for panel: PanelId) {
        snapshotProviders.removeValue(forKey: panel)
    }

    public func registerIncomingPreviewProvider(for panel: PanelId, provider: @escaping (Period, PanelId) -> UIImage?) {
        incomingPreviewProviders[panel] = provider
    }

    public func unregisterIncomingPreviewProvider(for panel: PanelId) {
        incomingPreviewProviders.removeValue(forKey: panel)
    }

    public func cancelTransition() {
        generation &+= 1
        lastDragOffsetY = 0
        isDraggingVertical = false
        cachedIncomingDirection = nil
        if liveOffsetY != 0 { liveOffsetY = 0 }
        clearExitingState()
        clearIncomingState()
    }

    public func canStep(direction: PeriodDirection, engine: TrainingEngine) -> Bool {
        nextIncomingTarget(direction: direction, engine: engine) != nil
    }

    public func nextIncomingTarget(direction: PeriodDirection, engine: TrainingEngine) -> (period: Period, templatePanel: PanelId)? {
        switch engine.paneMode {
        case .dual:
            guard let pair = SessionPeriodPlanner.stepDual(
                currentUpper: engine.upperPanel.period,
                currentLower: engine.lowerPanel.period,
                direction: direction,
                order: engine.sessionPeriodOrder,
                allCandles: engine.allCandles
            ) else { return nil }
            switch direction {
            case .toLarger:
                return (period: pair.lower, templatePanel: .lower)
            case .toSmaller:
                return (period: pair.upper, templatePanel: .upper)
            }
        case .single(let visible):
            let current = (visible == .upper) ? engine.upperPanel.period : engine.lowerPanel.period
            guard let next = SessionPeriodPlanner.stepSingle(
                current: current,
                direction: direction,
                order: engine.sessionPeriodOrder,
                allCandles: engine.allCandles
            ) else { return nil }
            return (period: next, templatePanel: visible)
        }
    }

    public func updateDrag(
        translationY: CGFloat,
        phase: GesturePhase,
        engine: TrainingEngine,
        panelHeight: CGFloat,
        dividerHeight: CGFloat = 0.5
    ) {
        if isReduceMotionEnabled() {
            isDraggingVertical = false
            lastDragOffsetY = 0
            cachedIncomingDirection = nil
            clearIncomingState()
            if liveOffsetY != 0 { liveOffsetY = 0 }
            return
        }
        switch phase {
        case .began:
            if exitingSnapshot != nil || liveOffsetY != 0 || incomingSnapshot != nil {
                cancelTransition()
            }
            isDraggingVertical = true
            applyLiveDrag(translationY: translationY, engine: engine, panelHeight: panelHeight, dividerHeight: dividerHeight)
        case .changed:
            if !isDraggingVertical {
                if exitingSnapshot != nil || liveOffsetY != 0 || incomingSnapshot != nil {
                    cancelTransition()
                }
                isDraggingVertical = true
            }
            applyLiveDrag(translationY: translationY, engine: engine, panelHeight: panelHeight, dividerHeight: dividerHeight)
        case .ended, .cancelled:
            isDraggingVertical = false
            lastDragOffsetY = 0
            cachedIncomingDirection = nil
            if liveOffsetY != 0 {
                generation &+= 1
                let token = generation
                withAnimation(Self.settleAnimationCurve) {
                    self.liveOffsetY = 0
                } completion: { [weak self] in
                    Task { @MainActor [weak self] in
                        self?.completeCancelSnapBack(forToken: token)
                    }
                }
            } else {
                clearIncomingState()
            }
        }
    }

    public func performAnimatedSwitch(
        swipe: SwipeDirection,
        engine: TrainingEngine,
        panelHeight: CGFloat,
        dividerHeight: CGFloat,
        velocityY: CGFloat = 0
    ) {
        isDraggingVertical = false
        cachedIncomingDirection = nil
        clearIncomingState()
        let dir = periodDirection(for: swipe)
        guard canStep(direction: dir, engine: engine) else {
            lastDragOffsetY = 0
            if isReduceMotionEnabled() {
                liveOffsetY = 0
            } else if liveOffsetY != 0 {
                withAnimation(Self.settleAnimationCurve) {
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
                  reduceMotion: isReduceMotionEnabled(),
                  velocityY: velocityY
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
            withAnimation(.timingCurve(0.20, 0.90, 0.30, 1.0, duration: plan.duration)) {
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
        clearExitingState()
    }

    internal func completeCancelSnapBack(forToken token: UInt64) {
        guard generation == token else { return }
        clearIncomingState()
    }

    private func applyLiveDrag(
        translationY: CGFloat,
        engine: TrainingEngine,
        panelHeight: CGFloat,
        dividerHeight: CGFloat
    ) {
        let dir: PeriodDirection = translationY < 0 ? .toLarger : .toSmaller
        let target = translationY != 0 ? nextIncomingTarget(direction: dir, engine: engine) : nil
        let canSwitch = target != nil
        let offset = PeriodSwipeTransitionLayout.dampedDragOffset(
            rawTranslationY: translationY,
            canSwitchInDirection: canSwitch,
            panelHeight: panelHeight
        )
        liveOffsetY = offset
        lastDragOffsetY = offset

        guard let target,
              let baseY = PeriodSwipeTransitionLayout.incomingBaseOffsetY(
                  paneMode: engine.paneMode,
                  direction: dir,
                  panelHeight: panelHeight,
                  dividerHeight: dividerHeight
              ) else {
            cachedIncomingDirection = nil
            clearIncomingState()
            return
        }

        if cachedIncomingDirection != dir || incomingSnapshot == nil {
            let provider = incomingPreviewProviders[target.templatePanel] ?? incomingPreviewProviders.values.first
            if let preview = provider?(target.period, target.templatePanel) {
                incomingSnapshot = preview
                incomingSnapshotHeight = panelHeight
                incomingBaseOffsetY = baseY
                incomingDirection = dir
                cachedIncomingDirection = dir
            } else {
                cachedIncomingDirection = nil
                clearIncomingState()
            }
        } else {
            if incomingSnapshotHeight != panelHeight { incomingSnapshotHeight = panelHeight }
            if incomingBaseOffsetY != baseY { incomingBaseOffsetY = baseY }
            if incomingDirection != dir { incomingDirection = dir }
        }
    }

    private func clearExitingState() {
        if exitingSnapshot != nil { exitingSnapshot = nil }
        if exitingSnapshotHeight != 0 { exitingSnapshotHeight = 0 }
        if exitingOffsetY != 0 { exitingOffsetY = 0 }
    }

    private func clearIncomingState() {
        if incomingSnapshot != nil { incomingSnapshot = nil }
        if incomingSnapshotHeight != 0 { incomingSnapshotHeight = 0 }
        if incomingBaseOffsetY != 0 { incomingBaseOffsetY = 0 }
        if incomingDirection != nil { incomingDirection = nil }
    }
}
#endif
