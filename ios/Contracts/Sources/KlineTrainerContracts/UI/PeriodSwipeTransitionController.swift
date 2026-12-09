// ios/Contracts/Sources/KlineTrainerContracts/UI/PeriodSwipeTransitionController.swift
// B2.6.1 §1.4: 多周期竖滑 CoreAnimation GPU 合成刚体传送带控制器（零逐帧 SwiftUI 重算）

#if canImport(UIKit)
import Foundation
import Observation
import QuartzCore
import SwiftUI
import UIKit

public struct PanelSnapshot: Sendable {
    public let image: UIImage
    public let size: CGSize

    public init(image: UIImage, size: CGSize) {
        self.image = image
        self.size = size
    }
}

@MainActor
final class PeriodConveyorHostView: UIView {
    private var activeStrip: UIView?
    private var activeBounceContentView: UIView?
    internal private(set) var activeHorizontalStripSpec: PeriodConveyorHorizontalDualStripSpec?
    internal private(set) var activeHorizontalBoundaryBounceSpec: PeriodConveyorHorizontalDualBounceSpec?
    internal var activeStripViewForTesting: UIView? { activeStrip }
    internal var activeBounceContentViewForTesting: UIView? { activeBounceContentView }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        isOpaque = false
        clipsToBounds = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func play(
        spec: PeriodConveyorStripSpec,
        images: [PeriodConveyorSlotRole: UIImage],
        token: UInt64,
        onComplete: @escaping @MainActor (UInt64) -> Void
    ) {
        cancelAnimation()

        let fallbackWidth = images.values.first?.size.width ?? 0
        let stripWidth = bounds.width > 0 ? bounds.width : fallbackWidth
        guard stripWidth > 0,
              let strip = buildSlotContainer(
                  frame: CGRect(x: 0, y: spec.startOriginY, width: stripWidth, height: spec.stripHeight),
                  slots: spec.slots,
                  dividerOffsetsY: spec.dividerOffsetsY,
                  dividerHeight: spec.dividerHeight,
                  images: images,
                  backgroundColor: .clear,
                  isOpaque: false
              ) else {
            return
        }

        addSubview(strip)
        activeStrip = strip
        commitSlideAnimation(layer: strip.layer, slideDeltaY: spec.slideDeltaY, duration: spec.duration, token: token, onComplete: onComplete)
    }

    func playHorizontalDual(
        spec: PeriodConveyorHorizontalDualStripSpec,
        images: [PeriodConveyorSlotRole: UIImage],
        token: UInt64,
        onComplete: @escaping @MainActor (UInt64) -> Void
    ) {
        cancelAnimation()

        let stripOrigin = CGRect(origin: CGPoint(x: 0, y: spec.startOriginY), size: spec.stripSize)
        guard let strip = buildHorizontalSlotContainer(
            frame: stripOrigin,
            slots: spec.slots,
            dividerFrame: spec.dividerFrame,
            images: images,
            backgroundColor: .clear,
            isOpaque: false
        ) else {
            return
        }

        addSubview(strip)
        activeStrip = strip
        activeHorizontalStripSpec = spec
        commitSlideAnimation(layer: strip.layer, slideDeltaY: spec.slideDeltaY, duration: spec.duration, token: token, onComplete: onComplete)
    }

    func playBoundaryBounce(
        spec: PeriodBoundaryBounceSpec,
        images: [PeriodConveyorSlotRole: UIImage],
        token: UInt64,
        onComplete: @escaping @MainActor (UInt64) -> Void
    ) {
        cancelAnimation()

        let fallbackWidth = images.values.first?.size.width ?? 0
        let stripWidth = bounds.width > 0 ? bounds.width : fallbackWidth
        guard stripWidth > 0 else { return }

        let resolvedScheme = ThemeController().resolve(trait: traitCollection)
        let backdropColor = UIChartPalette.forScheme(resolvedScheme).background

        let stripFrame = CGRect(x: 0, y: 0, width: stripWidth, height: spec.stripHeight)
        guard let contentView = buildSlotContainer(
            frame: stripFrame,
            slots: spec.slots,
            dividerOffsetsY: spec.dividerOffsetsY,
            dividerHeight: spec.dividerHeight,
            images: images,
            backgroundColor: backdropColor,
            isOpaque: true
        ) else {
            return
        }

        attachBounceBackdrop(
            frame: stripFrame,
            backdropColor: backdropColor,
            contentView: contentView,
            bounceDeltaY: spec.bounceDeltaY,
            duration: spec.duration,
            token: token,
            onComplete: onComplete
        )
    }

    func playHorizontalDualBoundaryBounce(
        spec: PeriodConveyorHorizontalDualBounceSpec,
        images: [PeriodConveyorSlotRole: UIImage],
        token: UInt64,
        onComplete: @escaping @MainActor (UInt64) -> Void
    ) {
        cancelAnimation()

        let resolvedScheme = ThemeController().resolve(trait: traitCollection)
        let backdropColor = UIChartPalette.forScheme(resolvedScheme).background
        let stripFrame = CGRect(origin: .zero, size: spec.stripSize)
        guard let contentView = buildHorizontalSlotContainer(
            frame: stripFrame,
            slots: spec.slots,
            dividerFrame: spec.dividerFrame,
            images: images,
            backgroundColor: backdropColor,
            isOpaque: true
        ) else {
            return
        }

        activeHorizontalBoundaryBounceSpec = spec
        attachBounceBackdrop(
            frame: stripFrame,
            backdropColor: backdropColor,
            contentView: contentView,
            bounceDeltaY: spec.bounceDeltaY,
            duration: spec.duration,
            token: token,
            onComplete: onComplete
        )
    }

    private func commitSlideAnimation(
        layer: CALayer,
        slideDeltaY: CGFloat,
        duration: TimeInterval,
        token: UInt64,
        onComplete: @escaping @MainActor (UInt64) -> Void
    ) {
        let points = PeriodSwipeTransitionLayout.timingControlPoints
        let animation = CABasicAnimation(keyPath: "transform.translation.y")
        animation.fromValue = CGFloat(0)
        animation.toValue = slideDeltaY
        animation.duration = duration
        animation.timingFunction = CAMediaTimingFunction(
            controlPoints: points.c1x, points.c1y, points.c2x, points.c2y
        )
        animation.isRemovedOnCompletion = false
        animation.fillMode = .forwards

        CATransaction.begin()
        CATransaction.setCompletionBlock {
            Task { @MainActor in
                onComplete(token)
            }
        }
        layer.transform = CATransform3DMakeTranslation(0, slideDeltaY, 0)
        layer.add(animation, forKey: "periodConveyorSlide")
        CATransaction.commit()
    }

    private func attachBounceBackdrop(
        frame: CGRect,
        backdropColor: UIColor,
        contentView: UIView,
        bounceDeltaY: CGFloat,
        duration: TimeInterval,
        token: UInt64,
        onComplete: @escaping @MainActor (UInt64) -> Void
    ) {
        // 不透明底板遮住下方活 KLineView，避免边界回弹露出缝隙时产生重影。
        let backdrop = UIView(frame: frame)
        backdrop.isUserInteractionEnabled = false
        backdrop.backgroundColor = backdropColor
        backdrop.isOpaque = true
        backdrop.clipsToBounds = true
        backdrop.addSubview(contentView)

        addSubview(backdrop)
        activeStrip = backdrop
        activeBounceContentView = contentView

        let animation = CAKeyframeAnimation(keyPath: "transform.translation.y")
        animation.values = [
            CGFloat(0),
            bounceDeltaY,
            -bounceDeltaY * 0.10,
            CGFloat(0)
        ]
        animation.keyTimes = [0, 0.38, 0.78, 1]
        animation.timingFunctions = [
            CAMediaTimingFunction(name: .easeOut),
            CAMediaTimingFunction(name: .easeInEaseOut),
            CAMediaTimingFunction(name: .easeOut)
        ]
        animation.duration = duration

        CATransaction.begin()
        CATransaction.setCompletionBlock {
            Task { @MainActor in
                onComplete(token)
            }
        }
        contentView.layer.transform = CATransform3DIdentity
        contentView.layer.add(animation, forKey: "periodBoundaryBounce")
        CATransaction.commit()
    }

    private func buildSlotContainer(
        frame: CGRect,
        slots: [PeriodConveyorSlotFrame],
        dividerOffsetsY: [CGFloat],
        dividerHeight: CGFloat,
        images: [PeriodConveyorSlotRole: UIImage],
        backgroundColor: UIColor,
        isOpaque: Bool
    ) -> UIView? {
        let container = UIView(frame: frame)
        container.isUserInteractionEnabled = false
        container.backgroundColor = backgroundColor
        container.isOpaque = isOpaque

        for slot in slots {
            guard let image = images[slot.role] else {
                return nil
            }
            let imageView = UIImageView(frame: CGRect(x: 0, y: slot.y, width: frame.width, height: slot.height))
            imageView.image = image
            imageView.contentMode = .scaleToFill
            imageView.isOpaque = true
            container.addSubview(imageView)
        }

        if dividerHeight > 0 {
            for offsetY in dividerOffsetsY {
                let divider = UIView(frame: CGRect(x: 0, y: offsetY, width: frame.width, height: dividerHeight))
                divider.backgroundColor = .separator
                divider.isUserInteractionEnabled = false
                container.addSubview(divider)
            }
        }
        return container
    }

    private func buildHorizontalSlotContainer(
        frame: CGRect,
        slots: [PeriodConveyorColumnSlotFrame],
        dividerFrame: CGRect?,
        images: [PeriodConveyorSlotRole: UIImage],
        backgroundColor: UIColor,
        isOpaque: Bool
    ) -> UIView? {
        let container = UIView(frame: frame)
        container.isUserInteractionEnabled = false
        container.backgroundColor = backgroundColor
        container.isOpaque = isOpaque

        for slot in slots {
            guard let image = images[slot.role] else {
                return nil
            }
            let imageView = UIImageView(frame: slot.frame)
            imageView.image = image
            imageView.contentMode = .scaleToFill
            imageView.isOpaque = true
            container.addSubview(imageView)
        }

        if let dividerFrame {
            let divider = UIView(frame: dividerFrame)
            divider.backgroundColor = .separator
            divider.isUserInteractionEnabled = false
            container.addSubview(divider)
        }
        return container
    }

    func cancelAnimation() {
        activeHorizontalStripSpec = nil
        activeHorizontalBoundaryBounceSpec = nil
        activeBounceContentView?.layer.removeAllAnimations()
        activeBounceContentView = nil
        if let strip = activeStrip {
            strip.layer.removeAllAnimations()
            strip.removeFromSuperview()
            activeStrip = nil
        }
    }
}

struct PeriodConveyorOverlayView: UIViewRepresentable {
    let controller: PeriodSwipeTransitionController

    func makeUIView(context: Context) -> PeriodConveyorHostView {
        let view = PeriodConveyorHostView(frame: .zero)
        controller.attachHostView(view)
        return view
    }

    func updateUIView(_ uiView: PeriodConveyorHostView, context: Context) {
        controller.attachHostView(uiView)
    }

    static func dismantleUIView(_ uiView: PeriodConveyorHostView, coordinator: ()) {
        uiView.cancelAnimation()
    }
}

@Observable
@MainActor
public final class PeriodSwipeTransitionController {
    private struct OwnedSnapshotProvider {
        let ownerID: ObjectIdentifier?
        let provider: () -> PanelSnapshot?
    }

    @ObservationIgnored public var dualPaneAxis: DualPaneLayoutAxis = .vertical
    @ObservationIgnored internal private(set) var generation: UInt64 = 0
    @ObservationIgnored internal private(set) var isAnimating: Bool = false
    @ObservationIgnored internal private(set) var activeStripSpec: PeriodConveyorStripSpec?
    @ObservationIgnored internal private(set) var activeBoundaryBounceSpec: PeriodBoundaryBounceSpec?
    @ObservationIgnored internal private(set) var activeHorizontalStripSpec: PeriodConveyorHorizontalDualStripSpec?
    @ObservationIgnored internal private(set) var activeHorizontalBoundaryBounceSpec: PeriodConveyorHorizontalDualBounceSpec?
    @ObservationIgnored private var preSwitchProviders: [PanelId: OwnedSnapshotProvider] = [:]
    @ObservationIgnored private var postSwitchProviders: [PanelId: OwnedSnapshotProvider] = [:]
    @ObservationIgnored private weak var hostView: PeriodConveyorHostView?
    @ObservationIgnored private let isReduceMotionEnabled: @MainActor () -> Bool

    public init(isReduceMotionEnabled: @escaping @MainActor () -> Bool = { UIAccessibility.isReduceMotionEnabled }) {
        self.isReduceMotionEnabled = isReduceMotionEnabled
    }

    internal func attachHostView(_ view: PeriodConveyorHostView) {
        if hostView !== view {
            hostView?.cancelAnimation()
            hostView = view
        }
    }

    internal func detachHostView(_ view: PeriodConveyorHostView) {
        view.cancelAnimation()
        if hostView === view {
            hostView = nil
        }
    }

    public func registerPreSwitchSnapshotProvider(
        for panel: PanelId,
        owner: AnyObject? = nil,
        provider: @escaping () -> PanelSnapshot?
    ) {
        preSwitchProviders[panel] = OwnedSnapshotProvider(
            ownerID: owner.map(ObjectIdentifier.init),
            provider: provider
        )
    }

    public func registerPostSwitchSnapshotProvider(
        for panel: PanelId,
        owner: AnyObject? = nil,
        provider: @escaping () -> PanelSnapshot?
    ) {
        postSwitchProviders[panel] = OwnedSnapshotProvider(
            ownerID: owner.map(ObjectIdentifier.init),
            provider: provider
        )
    }

    public func unregisterSnapshotProviders(for panel: PanelId, owner: AnyObject? = nil) {
        guard let owner else {
            preSwitchProviders.removeValue(forKey: panel)
            postSwitchProviders.removeValue(forKey: panel)
            return
        }
        let ownerID = ObjectIdentifier(owner)
        if preSwitchProviders[panel]?.ownerID == ownerID {
            preSwitchProviders.removeValue(forKey: panel)
        }
        if postSwitchProviders[panel]?.ownerID == ownerID {
            postSwitchProviders.removeValue(forKey: panel)
        }
    }

    public func cancelTransition() {
        generation &+= 1
        isAnimating = false
        activeStripSpec = nil
        activeBoundaryBounceSpec = nil
        activeHorizontalStripSpec = nil
        activeHorizontalBoundaryBounceSpec = nil
        hostView?.cancelAnimation()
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

    public func performAnimatedSwitch(
        swipe: SwipeDirection,
        engine: TrainingEngine,
        velocityY: CGFloat = 0
    ) {
        let dir = periodDirection(for: swipe)
        guard canStep(direction: dir, engine: engine) else {
            performBoundaryBounce(swipe: swipe, engine: engine, velocityY: velocityY)
            return
        }
        guard !isReduceMotionEnabled() else {
            cancelTransition()
            engine.switchPeriodCombo(direction: dir)
            return
        }

        cancelTransition()

        let mode = engine.paneMode
        if mode == .dual, dualPaneAxis == .horizontal {
            performHorizontalDualSwitch(swipe: swipe, direction: dir, engine: engine, velocityY: velocityY)
            return
        }

        let exitingSnap = captureExitingSnapshot(mode: mode, swipe: swipe)
        let before = (engine.upperPanel.period, engine.lowerPanel.period)
        engine.switchPeriodCombo(direction: dir)
        let changed = (engine.upperPanel.period, engine.lowerPanel.period) != before
        guard changed, let exitingSnap else {
            cancelTransition()
            return
        }

        guard let payload = capturePostSwitchPayload(mode: mode, swipe: swipe, exiting: exitingSnap) else {
            return
        }
        let dividerHeight = resolvedDividerHeight(
            paneMode: mode,
            upperHeight: payload.upperHeight,
            lowerHeight: payload.lowerHeight
        )
        guard let spec = PeriodSwipeTransitionLayout.makeStripSpec(
            paneMode: mode,
            swipe: swipe,
            upperHeight: payload.upperHeight,
            lowerHeight: payload.lowerHeight,
            dividerHeight: dividerHeight,
            reduceMotion: false,
            velocityY: velocityY
        ) else {
            return
        }

        generation &+= 1
        let token = generation
        isAnimating = true
        activeStripSpec = spec

        hostView?.play(spec: spec, images: payload.images, token: token) { [weak self] finishedToken in
            self?.completeTransition(forToken: finishedToken)
        }
    }

    private func performBoundaryBounce(
        swipe: SwipeDirection,
        engine: TrainingEngine,
        velocityY: CGFloat
    ) {
        guard !isReduceMotionEnabled() else {
            cancelTransition()
            return
        }
        cancelTransition()

        let mode = engine.paneMode
        if mode == .dual, dualPaneAxis == .horizontal {
            performHorizontalDualBoundaryBounce(swipe: swipe, velocityY: velocityY)
            return
        }
        let images: [PeriodConveyorSlotRole: UIImage]
        let upperHeight: CGFloat
        let lowerHeight: CGFloat

        switch mode {
        case .dual:
            guard let upperSnap = preSwitchProviders[.upper]?.provider(),
                  let lowerSnap = preSwitchProviders[.lower]?.provider() else {
                return
            }
            images = [.currentUpper: upperSnap.image, .currentLower: lowerSnap.image]
            upperHeight = upperSnap.size.height
            lowerHeight = lowerSnap.size.height
        case .single(let visible):
            guard let singleSnap = preSwitchProviders[visible]?.provider() else {
                return
            }
            images = [.currentSingle: singleSnap.image]
            upperHeight = (visible == .upper) ? singleSnap.size.height : 0
            lowerHeight = (visible == .lower) ? singleSnap.size.height : 0
        }

        let dividerHeight = resolvedDividerHeight(
            paneMode: mode,
            upperHeight: upperHeight,
            lowerHeight: lowerHeight
        )
        guard let spec = PeriodSwipeTransitionLayout.makeBoundaryBounceSpec(
            paneMode: mode,
            swipe: swipe,
            upperHeight: upperHeight,
            lowerHeight: lowerHeight,
            dividerHeight: dividerHeight,
            reduceMotion: false,
            velocityY: velocityY
        ) else {
            return
        }

        generation &+= 1
        let token = generation
        isAnimating = true
        activeBoundaryBounceSpec = spec

        hostView?.playBoundaryBounce(spec: spec, images: images, token: token) { [weak self] finishedToken in
            self?.completeTransition(forToken: finishedToken)
        }
    }

    private func captureExitingSnapshot(mode: PaneDisplayMode, swipe: SwipeDirection) -> PanelSnapshot? {
        switch (mode, swipe) {
        case (.dual, .up):
            return preSwitchProviders[.upper]?.provider()
        case (.dual, .down):
            return preSwitchProviders[.lower]?.provider()
        case (.single(let visible), _):
            return preSwitchProviders[visible]?.provider()
        }
    }

    private func capturePostSwitchPayload(
        mode: PaneDisplayMode,
        swipe: SwipeDirection,
        exiting: PanelSnapshot
    ) -> (images: [PeriodConveyorSlotRole: UIImage], upperHeight: CGFloat, lowerHeight: CGFloat)? {
        switch mode {
        case .dual:
            guard let newUpper = postSwitchProviders[.upper]?.provider(),
                  let newLower = postSwitchProviders[.lower]?.provider() else {
                return nil
            }
            let exitingRole: PeriodConveyorSlotRole = (swipe == .up) ? .exitingUpper : .exitingLower
            return (
                images: [exitingRole: exiting.image, .newUpper: newUpper.image, .newLower: newLower.image],
                upperHeight: newUpper.size.height,
                lowerHeight: newLower.size.height
            )
        case .single(let visible):
            guard let newSingle = postSwitchProviders[visible]?.provider() else {
                return nil
            }
            return (
                images: [.exitingSingle: exiting.image, .newSingle: newSingle.image],
                upperHeight: (visible == .upper) ? newSingle.size.height : 0,
                lowerHeight: (visible == .lower) ? newSingle.size.height : 0
            )
        }
    }

    internal func completeTransition(forToken token: UInt64) {
        guard generation == token else { return }
        isAnimating = false
        activeStripSpec = nil
        activeBoundaryBounceSpec = nil
        activeHorizontalStripSpec = nil
        activeHorizontalBoundaryBounceSpec = nil
        hostView?.cancelAnimation()
    }

    private func performHorizontalDualSwitch(
        swipe: SwipeDirection,
        direction: PeriodDirection,
        engine: TrainingEngine,
        velocityY: CGFloat
    ) {
        let oldLeft = preSwitchProviders[.upper]?.provider()
        let oldRight = preSwitchProviders[.lower]?.provider()
        let before = (engine.upperPanel.period, engine.lowerPanel.period)
        engine.switchPeriodCombo(direction: direction)
        let changed = (engine.upperPanel.period, engine.lowerPanel.period) != before
        guard changed,
              let oldLeft,
              let oldRight,
              let newLeft = postSwitchProviders[.upper]?.provider(),
              let newRight = postSwitchProviders[.lower]?.provider() else {
            cancelTransition()
            return
        }

        let panelHeight = min(oldLeft.size.height, oldRight.size.height, newLeft.size.height, newRight.size.height)
        let dividerWidth = resolvedDividerWidth(leftWidth: newLeft.size.width, rightWidth: newRight.size.width)
        guard let spec = PeriodSwipeTransitionLayout.makeHorizontalDualStripSpec(
            swipe: swipe,
            leftWidth: newLeft.size.width,
            rightWidth: newRight.size.width,
            panelHeight: panelHeight,
            dividerWidth: dividerWidth,
            reduceMotion: false,
            velocityY: velocityY
        ) else {
            return
        }

        let images: [PeriodConveyorSlotRole: UIImage] = [
            .exitingUpper: oldLeft.image,
            .exitingLower: oldRight.image,
            .newUpper: newLeft.image,
            .newLower: newRight.image
        ]

        generation &+= 1
        let token = generation
        isAnimating = true
        activeHorizontalStripSpec = spec

        hostView?.playHorizontalDual(spec: spec, images: images, token: token) { [weak self] finishedToken in
            self?.completeTransition(forToken: finishedToken)
        }
    }

    private func performHorizontalDualBoundaryBounce(
        swipe: SwipeDirection,
        velocityY: CGFloat
    ) {
        guard let leftSnap = preSwitchProviders[.upper]?.provider(),
              let rightSnap = preSwitchProviders[.lower]?.provider() else {
            return
        }
        let panelHeight = min(leftSnap.size.height, rightSnap.size.height)
        let dividerWidth = resolvedDividerWidth(leftWidth: leftSnap.size.width, rightWidth: rightSnap.size.width)
        guard let spec = PeriodSwipeTransitionLayout.makeHorizontalDualBounceSpec(
            swipe: swipe,
            leftWidth: leftSnap.size.width,
            rightWidth: rightSnap.size.width,
            panelHeight: panelHeight,
            dividerWidth: dividerWidth,
            reduceMotion: false,
            velocityY: velocityY
        ) else {
            return
        }

        let images: [PeriodConveyorSlotRole: UIImage] = [
            .currentUpper: leftSnap.image,
            .currentLower: rightSnap.image
        ]

        generation &+= 1
        let token = generation
        isAnimating = true
        activeHorizontalBoundaryBounceSpec = spec

        hostView?.playHorizontalDualBoundaryBounce(spec: spec, images: images, token: token) { [weak self] finishedToken in
            self?.completeTransition(forToken: finishedToken)
        }
    }

    private func resolvedDividerWidth(leftWidth: CGFloat, rightWidth: CGFloat) -> CGFloat {
        if let hostView, hostView.bounds.width > 0 {
            let rawGap = hostView.bounds.width - leftWidth - rightWidth
            if rawGap > 0 && rawGap <= 2.0 {
                return rawGap
            }
            return 1.0 / max(1.0, hostView.traitCollection.displayScale)
        }
        return 1.0
    }

    private func resolvedDividerHeight(
        paneMode: PaneDisplayMode,
        upperHeight: CGFloat,
        lowerHeight: CGFloat
    ) -> CGFloat {
        guard paneMode == .dual else { return 0 }
        if let hostView, hostView.bounds.height > 0 {
            let rawGap = hostView.bounds.height - upperHeight - lowerHeight
            if rawGap > 0 && rawGap <= 2.0 {
                return rawGap
            }
            return 1.0 / max(1.0, hostView.traitCollection.displayScale)
        }
        return 0.5
    }
}
#endif
