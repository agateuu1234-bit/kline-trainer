// ios/Contracts/Sources/KlineTrainerContracts/UI/PeriodSwipeTransitionController.swift
// B2.6.1 & D1.6.2: 多周期竖滑 CoreAnimation 动效合成与实时跟手控制器（零逐帧 SwiftUI/@Observable 重算）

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

public protocol PeriodSwipeHapticsSink: AnyObject {
    @MainActor func triggerCommitFeedback(for preset: PeriodSwipePreset)
    @MainActor func triggerBoundaryFeedback(for preset: PeriodSwipePreset)
}

@MainActor
private final class SystemPeriodSwipeHapticsSink: PeriodSwipeHapticsSink {
    private var selectionGenerator: UISelectionFeedbackGenerator?
    private var lightImpactGenerator: UIImpactFeedbackGenerator?
    private var softImpactGenerator: UIImpactFeedbackGenerator?

    func triggerCommitFeedback(for preset: PeriodSwipePreset) {
        switch preset {
        case .baseline:
            return
        case .parallaxLayered:
            let generator = lightImpactGenerator ?? UIImpactFeedbackGenerator(style: .light)
            lightImpactGenerator = generator
            generator.prepare()
            generator.impactOccurred(intensity: 0.9)
        case .wenhuaReplica, .wenhuaSteady, .dampedSpring, .interactiveDrag:
            let generator = selectionGenerator ?? UISelectionFeedbackGenerator()
            selectionGenerator = generator
            generator.prepare()
            generator.selectionChanged()
        }
    }

    func triggerBoundaryFeedback(for preset: PeriodSwipePreset) {
        guard preset != .baseline else { return }
        let generator = softImpactGenerator ?? UIImpactFeedbackGenerator(style: .soft)
        softImpactGenerator = generator
        generator.prepare()
        generator.impactOccurred(intensity: 0.75)
    }
}

/// D1.6.2 统一横滑触边触觉调度器：受单一「图表触觉反馈」总开关控制，带 0.12s 防连震冷却。
@MainActor
final class ChartBoundaryHapticsDispatcher {
    static let shared = ChartBoundaryHapticsDispatcher()

    private var softImpactGenerator: UIImpactFeedbackGenerator?
    private var lastTriggerTime: CFTimeInterval = -.greatestFiniteMagnitude
    private let minInterval: CFTimeInterval = 0.12

    init() {}

    func triggerHorizontalBoundaryIfEnabled(
        userDefaults: UserDefaults = .standard,
        now: CFTimeInterval = CACurrentMediaTime(),
        onFire: (() -> Void)? = nil
    ) {
        guard PeriodSwipeLabPreferences.currentConfig(userDefaults: userDefaults)
            .effectiveHorizontalBoundaryHapticsEnabled else {
            return
        }
        guard (now - lastTriggerTime) >= minInterval else { return }
        lastTriggerTime = now
        if let onFire {
            onFire()
            return
        }
        let generator = softImpactGenerator ?? UIImpactFeedbackGenerator(style: .soft)
        softImpactGenerator = generator
        generator.prepare()
        generator.impactOccurred(intensity: 0.75)
    }
}

@MainActor
final class PeriodConveyorHostView: UIView {
    var chartSkin: AppChartSkin = .default
    private var activeStrip: UIView?
    private var activeBounceContentView: UIView?
    internal private(set) var activeHorizontalStripSpec: PeriodConveyorHorizontalDualStripSpec?
    internal private(set) var activeHorizontalBoundaryBounceSpec: PeriodConveyorHorizontalDualBounceSpec?
    internal private(set) var activeParallaxOutgoingViewForTesting: UIView?
    internal private(set) var activeParallaxDimScrimForTesting: UIView?
    internal private(set) var activeParallaxIncomingViewForTesting: UIView?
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
        swipe: SwipeDirection,
        images: [PeriodConveyorSlotRole: UIImage],
        velocityY: CGFloat,
        token: UInt64,
        onComplete: @escaping @MainActor (UInt64) -> Void
    ) {
        let fallbackWidth = images.values.first?.size.width ?? 0
        let stripWidth = bounds.width > 0 ? bounds.width : fallbackWidth
        guard stripWidth > 0 else { return }

        if let parallax = spec.animationProfile.parallax {
            playParallaxVertical(
                spec: spec,
                swipe: swipe,
                stripWidth: stripWidth,
                images: images,
                parallax: parallax,
                token: token,
                onComplete: onComplete
            )
            return
        }

        guard let strip = buildSlotContainer(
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

        replaceActiveStripAtomically(with: strip)
        commitSlideAnimation(
            layer: strip.layer,
            fromValue: 0,
            slideDeltaY: spec.slideDeltaY,
            velocityY: velocityY,
            profile: spec.animationProfile,
            token: token,
            onComplete: onComplete
        )
    }

    func playHorizontalDual(
        spec: PeriodConveyorHorizontalDualStripSpec,
        swipe: SwipeDirection,
        images: [PeriodConveyorSlotRole: UIImage],
        velocityY: CGFloat,
        token: UInt64,
        onComplete: @escaping @MainActor (UInt64) -> Void
    ) {
        if let parallax = spec.animationProfile.parallax {
            playParallaxHorizontalDual(
                spec: spec,
                swipe: swipe,
                images: images,
                parallax: parallax,
                token: token,
                onComplete: onComplete
            )
            return
        }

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

        replaceActiveStripAtomically(with: strip, horizontalStripSpec: spec)
        commitSlideAnimation(
            layer: strip.layer,
            fromValue: 0,
            slideDeltaY: spec.slideDeltaY,
            velocityY: velocityY,
            profile: spec.animationProfile,
            token: token,
            onComplete: onComplete
        )
    }

    func mountInteractiveStrip(
        spec: PeriodConveyorStripSpec,
        images: [PeriodConveyorSlotRole: UIImage]
    ) -> Bool {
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
            return false
        }
        replaceActiveStripAtomically(with: strip)
        return true
    }

    func mountInteractiveHorizontalDualStrip(
        spec: PeriodConveyorHorizontalDualStripSpec,
        images: [PeriodConveyorSlotRole: UIImage]
    ) -> Bool {
        let stripOrigin = CGRect(origin: CGPoint(x: 0, y: spec.startOriginY), size: spec.stripSize)
        guard let strip = buildHorizontalSlotContainer(
            frame: stripOrigin,
            slots: spec.slots,
            dividerFrame: spec.dividerFrame,
            images: images,
            backgroundColor: .clear,
            isOpaque: false
        ) else {
            return false
        }
        replaceActiveStripAtomically(with: strip, horizontalStripSpec: spec)
        return true
    }

    func mountInteractiveBoundaryBackdrop(
        spec: PeriodBoundaryBounceSpec,
        images: [PeriodConveyorSlotRole: UIImage]
    ) -> Bool {
        let fallbackWidth = images.values.first?.size.width ?? 0
        let stripWidth = bounds.width > 0 ? bounds.width : fallbackWidth
        guard stripWidth > 0 else { return false }
        let backdropColor = resolvedBackdropColor()
        let frame = CGRect(x: 0, y: 0, width: stripWidth, height: spec.stripHeight)
        guard let strip = buildSlotContainer(
            frame: frame,
            slots: spec.slots,
            dividerOffsetsY: spec.dividerOffsetsY,
            dividerHeight: spec.dividerHeight,
            images: images,
            backgroundColor: backdropColor,
            isOpaque: true
        ) else {
            return false
        }
        replaceActiveStripAtomically(with: strip)
        return true
    }

    func mountInteractiveHorizontalDualBoundaryBackdrop(
        spec: PeriodConveyorHorizontalDualBounceSpec,
        images: [PeriodConveyorSlotRole: UIImage]
    ) -> Bool {
        let backdropColor = resolvedBackdropColor()
        let frame = CGRect(origin: .zero, size: spec.stripSize)
        guard let strip = buildHorizontalSlotContainer(
            frame: frame,
            slots: spec.slots,
            dividerFrame: spec.dividerFrame,
            images: images,
            backgroundColor: backdropColor,
            isOpaque: true
        ) else {
            return false
        }
        replaceActiveStripAtomically(with: strip, horizontalBounceSpec: spec)
        return true
    }

    func updateInteractiveTranslation(_ translationY: CGFloat) {
        guard let strip = activeStrip else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        strip.layer.removeAllAnimations()
        strip.layer.setAffineTransform(CGAffineTransform(translationX: 0, y: translationY))
        CATransaction.commit()
    }

    func animateInteractiveSettle(
        toValue: CGFloat,
        velocityY: CGFloat,
        profile: PeriodSwipeAnimationProfile,
        token: UInt64,
        onComplete: @escaping @MainActor (UInt64) -> Void
    ) {
        guard let strip = activeStrip else {
            onComplete(token)
            return
        }
        let fromValue = strip.layer.affineTransform().ty
        commitSlideAnimation(
            layer: strip.layer,
            fromValue: fromValue,
            slideDeltaY: toValue,
            velocityY: velocityY,
            profile: profile,
            token: token,
            onComplete: onComplete
        )
    }

    func playBoundaryBounce(
        spec: PeriodBoundaryBounceSpec,
        images: [PeriodConveyorSlotRole: UIImage],
        token: UInt64,
        onComplete: @escaping @MainActor (UInt64) -> Void
    ) {
        let fallbackWidth = images.values.first?.size.width ?? 0
        let stripWidth = bounds.width > 0 ? bounds.width : fallbackWidth
        guard stripWidth > 0 else { return }

        let backdropColor = resolvedBackdropColor()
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
        let backdropColor = resolvedBackdropColor()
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

        attachBounceBackdrop(
            frame: stripFrame,
            backdropColor: backdropColor,
            contentView: contentView,
            bounceDeltaY: spec.bounceDeltaY,
            duration: spec.duration,
            horizontalBounceSpec: spec,
            token: token,
            onComplete: onComplete
        )
    }

    // MARK: - Parallax Container Builders

    private func playParallaxVertical(
        spec: PeriodConveyorStripSpec,
        swipe: SwipeDirection,
        stripWidth: CGFloat,
        images: [PeriodConveyorSlotRole: UIImage],
        parallax: PeriodSwipeParallaxSpec,
        token: UInt64,
        onComplete: @escaping @MainActor (UInt64) -> Void
    ) {
        let travelDistance = abs(spec.slideDeltaY)
        let viewportHeight = bounds.height > 0 ? bounds.height : travelDistance
        let backdropColor = resolvedBackdropColor()

        let outgoingRoles: [PeriodConveyorSlotRole] = [.exitingSingle, .exitingUpper, .exitingLower]
        let incomingRoles: [PeriodConveyorSlotRole] = [.newSingle, .newUpper, .newLower]
        let outgoingSlots = spec.slots.filter { outgoingRoles.contains($0.role) }
        let incomingSlots = spec.slots.filter { incomingRoles.contains($0.role) }
        guard !outgoingSlots.isEmpty, !incomingSlots.isEmpty else { return }

        let containerFrame = CGRect(x: 0, y: 0, width: stripWidth, height: viewportHeight)
        let root = UIView(frame: containerFrame)
        root.isUserInteractionEnabled = false
        root.backgroundColor = backdropColor
        root.isOpaque = true

        let outgoingStartY = -(outgoingSlots.first?.y ?? 0)
        let normalizedOutgoingSlots = outgoingSlots.map {
            PeriodConveyorSlotFrame(role: $0.role, y: $0.y + outgoingStartY, height: $0.height)
        }
        guard let outgoing = buildSlotContainer(
            frame: CGRect(x: 0, y: 0, width: stripWidth, height: travelDistance),
            slots: normalizedOutgoingSlots,
            dividerOffsetsY: [],
            dividerHeight: 0,
            images: images,
            backgroundColor: backdropColor,
            isOpaque: true
        ) else { return }

        let incomingBaseY = incomingSlots.first?.y ?? 0
        let incomingHeight = max(viewportHeight, (incomingSlots.last.map { $0.y + $0.height } ?? viewportHeight) - incomingBaseY)
        let normalizedIncomingSlots = incomingSlots.map {
            PeriodConveyorSlotFrame(role: $0.role, y: $0.y - incomingBaseY, height: $0.height)
        }
        let incomingDividerOffsets = spec.dividerOffsetsY
            .map { $0 - incomingBaseY }
            .filter { $0 > 0 && $0 < incomingHeight }

        guard let incoming = buildSlotContainer(
            frame: CGRect(
                x: 0,
                y: swipe == .up ? travelDistance : -incomingHeight,
                width: stripWidth,
                height: incomingHeight
            ),
            slots: normalizedIncomingSlots,
            dividerOffsetsY: incomingDividerOffsets,
            dividerHeight: spec.dividerHeight,
            images: images,
            backgroundColor: backdropColor,
            isOpaque: true
        ) else { return }

        runParallaxCompositeAnimation(
            root: root,
            outgoing: outgoing,
            incoming: incoming,
            slideDeltaY: spec.slideDeltaY,
            parallax: parallax,
            profile: spec.animationProfile,
            horizontalStripSpec: nil,
            token: token,
            onComplete: onComplete
        )
    }

    private func playParallaxHorizontalDual(
        spec: PeriodConveyorHorizontalDualStripSpec,
        swipe: SwipeDirection,
        images: [PeriodConveyorSlotRole: UIImage],
        parallax: PeriodSwipeParallaxSpec,
        token: UInt64,
        onComplete: @escaping @MainActor (UInt64) -> Void
    ) {
        let travelDistance = abs(spec.slideDeltaY)
        let backdropColor = resolvedBackdropColor()
        let root = UIView(frame: CGRect(origin: .zero, size: CGSize(width: spec.stripSize.width, height: travelDistance)))
        root.isUserInteractionEnabled = false
        root.backgroundColor = backdropColor
        root.isOpaque = true

        let outgoingRoles: [PeriodConveyorSlotRole] = [.exitingUpper, .exitingLower]
        let incomingRoles: [PeriodConveyorSlotRole] = [.newUpper, .newLower]
        let outgoingSlots = spec.slots.filter { outgoingRoles.contains($0.role) }.map {
            PeriodConveyorColumnSlotFrame(role: $0.role, frame: CGRect(x: $0.frame.minX, y: 0, width: $0.frame.width, height: $0.frame.height))
        }
        let incomingSlots = spec.slots.filter { incomingRoles.contains($0.role) }.map {
            PeriodConveyorColumnSlotFrame(role: $0.role, frame: CGRect(x: $0.frame.minX, y: 0, width: $0.frame.width, height: $0.frame.height))
        }
        let layerDivider = spec.dividerFrame.map {
            CGRect(x: $0.minX, y: 0, width: $0.width, height: travelDistance)
        }
        guard let outgoing = buildHorizontalSlotContainer(
            frame: CGRect(x: 0, y: 0, width: spec.stripSize.width, height: travelDistance),
            slots: outgoingSlots,
            dividerFrame: layerDivider,
            images: images,
            backgroundColor: backdropColor,
            isOpaque: true
        ), let incoming = buildHorizontalSlotContainer(
            frame: CGRect(x: 0, y: swipe == .up ? travelDistance : -travelDistance, width: spec.stripSize.width, height: travelDistance),
            slots: incomingSlots,
            dividerFrame: layerDivider,
            images: images,
            backgroundColor: backdropColor,
            isOpaque: true
        ) else {
            return
        }

        runParallaxCompositeAnimation(
            root: root,
            outgoing: outgoing,
            incoming: incoming,
            slideDeltaY: spec.slideDeltaY,
            parallax: parallax,
            profile: spec.animationProfile,
            horizontalStripSpec: spec,
            token: token,
            onComplete: onComplete
        )
    }

    private func runParallaxCompositeAnimation(
        root: UIView,
        outgoing: UIView,
        incoming: UIView,
        slideDeltaY: CGFloat,
        parallax: PeriodSwipeParallaxSpec,
        profile: PeriodSwipeAnimationProfile,
        horizontalStripSpec: PeriodConveyorHorizontalDualStripSpec?,
        token: UInt64,
        onComplete: @escaping @MainActor (UInt64) -> Void
    ) {
        let dimScrim = UIView(frame: outgoing.bounds)
        dimScrim.backgroundColor = .black
        dimScrim.alpha = 0
        dimScrim.isUserInteractionEnabled = false
        outgoing.addSubview(dimScrim)

        let edgeLineY: CGFloat = slideDeltaY < 0 ? 0 : max(0, incoming.bounds.height - parallax.dividerLineWidth)
        let hairline = UIView(frame: CGRect(x: 0, y: edgeLineY, width: incoming.bounds.width, height: parallax.dividerLineWidth))
        hairline.backgroundColor = .separator
        hairline.isUserInteractionEnabled = false
        incoming.addSubview(hairline)

        incoming.layer.shadowColor = UIColor.black.cgColor
        incoming.layer.shadowOpacity = Float(parallax.edgeShadowOpacity)
        incoming.layer.shadowRadius = 8
        incoming.layer.shadowOffset = CGSize(width: 0, height: slideDeltaY < 0 ? -3 : 3)

        root.addSubview(outgoing)
        root.addSubview(incoming)

        replaceActiveStripAtomically(with: root, horizontalStripSpec: horizontalStripSpec)
        activeParallaxOutgoingViewForTesting = outgoing
        activeParallaxDimScrimForTesting = dimScrim
        activeParallaxIncomingViewForTesting = incoming

        let points: PeriodTimingControlPoints
        if case .cubicBezier(let p, _) = profile.timingMode {
            points = p
        } else {
            points = PeriodSwipeTransitionLayout.timingControlPoints
        }
        let timing = CAMediaTimingFunction(controlPoints: points.c1x, points.c1y, points.c2x, points.c2y)

        let outSlide = CABasicAnimation(keyPath: "transform.translation.y")
        outSlide.fromValue = CGFloat(0)
        outSlide.toValue = slideDeltaY * parallax.outgoingTranslationFactor
        outSlide.duration = profile.duration
        outSlide.timingFunction = timing
        outSlide.isRemovedOnCompletion = false
        outSlide.fillMode = .forwards

        let dimAnim = CABasicAnimation(keyPath: "opacity")
        dimAnim.fromValue = CGFloat(0)
        dimAnim.toValue = parallax.outgoingDimAlpha
        dimAnim.duration = profile.duration
        dimAnim.timingFunction = timing
        dimAnim.isRemovedOnCompletion = false
        dimAnim.fillMode = .forwards

        let inSlide = CABasicAnimation(keyPath: "transform.translation.y")
        inSlide.fromValue = CGFloat(0)
        inSlide.toValue = slideDeltaY
        inSlide.duration = profile.duration
        inSlide.timingFunction = timing
        inSlide.isRemovedOnCompletion = false
        inSlide.fillMode = .forwards

        CATransaction.begin()
        CATransaction.setCompletionBlock {
            Task { @MainActor in
                onComplete(token)
            }
        }
        outgoing.layer.add(outSlide, forKey: "parallaxOutgoingSlide")
        dimScrim.layer.add(dimAnim, forKey: "parallaxDimFade")
        incoming.layer.add(inSlide, forKey: "periodConveyorSlide")
        CATransaction.commit()
    }

    // MARK: - CoreAnimation Execution

    internal var resolvedBackdropColorForTesting: UIColor { resolvedBackdropColor() }

    private func resolvedBackdropColor() -> UIColor {
        let effectiveTraits = overrideUserInterfaceStyle == .unspecified
            ? traitCollection
            : traitCollection.modifyingTraits { $0.userInterfaceStyle = overrideUserInterfaceStyle }
        if chartSkin.usesOpaqueCanvasBackground {
            let baseScheme: AppColorScheme = (effectiveTraits.userInterfaceStyle == .dark) ? .dark : .light
            let effectiveScheme = chartSkin.effectiveColorScheme(for: baseScheme)
            return UIChartPalette.palette(for: effectiveScheme, skin: chartSkin).background
        }
        return UIColor.systemBackground.resolvedColor(with: effectiveTraits)
    }

    private func replaceActiveStripAtomically(
        with newStrip: UIView,
        horizontalStripSpec: PeriodConveyorHorizontalDualStripSpec? = nil,
        horizontalBounceSpec: PeriodConveyorHorizontalDualBounceSpec? = nil
    ) {
        let previousStrip = activeStrip
        let previousBounce = activeBounceContentView

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        activeParallaxOutgoingViewForTesting = nil
        activeParallaxDimScrimForTesting = nil
        activeParallaxIncomingViewForTesting = nil
        activeBounceContentView = nil
        activeHorizontalStripSpec = horizontalStripSpec
        activeHorizontalBoundaryBounceSpec = horizontalBounceSpec
        addSubview(newStrip)
        activeStrip = newStrip
        previousBounce?.layer.removeAllAnimations()
        previousStrip?.layer.removeAllAnimations()
        previousStrip?.removeFromSuperview()
        CATransaction.commit()
    }

    private func commitSlideAnimation(
        layer: CALayer,
        fromValue: CGFloat,
        slideDeltaY: CGFloat,
        velocityY: CGFloat,
        profile: PeriodSwipeAnimationProfile,
        token: UInt64,
        onComplete: @escaping @MainActor (UInt64) -> Void
    ) {
        let animation: CABasicAnimation
        switch profile.timingMode {
        case .cubicBezier(let points, let duration):
            let basic = CABasicAnimation(keyPath: "transform.translation.y")
            basic.fromValue = fromValue
            basic.toValue = slideDeltaY
            basic.duration = duration
            basic.timingFunction = CAMediaTimingFunction(
                controlPoints: points.c1x, points.c1y, points.c2x, points.c2y
            )
            animation = basic
        case .spring(let springSpec):
            let spring = CASpringAnimation(keyPath: "transform.translation.y")
            spring.fromValue = fromValue
            spring.toValue = slideDeltaY
            spring.mass = springSpec.mass
            spring.stiffness = springSpec.stiffness
            spring.damping = springSpec.damping
            spring.initialVelocity = springSpec.normalizedInitialVelocity(
                gestureVelocityY: velocityY,
                travelDistance: slideDeltaY - fromValue
            )
            spring.duration = spring.settlingDuration
            animation = spring
        }
        animation.isRemovedOnCompletion = false
        animation.fillMode = .forwards

        CATransaction.begin()
        CATransaction.setCompletionBlock {
            Task { @MainActor in
                onComplete(token)
            }
        }
        layer.setAffineTransform(CGAffineTransform(translationX: 0, y: slideDeltaY))
        layer.add(animation, forKey: "periodConveyorSlide")
        CATransaction.commit()
    }

    private func attachBounceBackdrop(
        frame: CGRect,
        backdropColor: UIColor,
        contentView: UIView,
        bounceDeltaY: CGFloat,
        duration: TimeInterval,
        horizontalBounceSpec: PeriodConveyorHorizontalDualBounceSpec? = nil,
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

        replaceActiveStripAtomically(with: backdrop, horizontalBounceSpec: horizontalBounceSpec)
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
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        activeHorizontalStripSpec = nil
        activeHorizontalBoundaryBounceSpec = nil
        activeParallaxOutgoingViewForTesting = nil
        activeParallaxDimScrimForTesting = nil
        activeParallaxIncomingViewForTesting = nil
        activeBounceContentView?.layer.removeAllAnimations()
        activeBounceContentView = nil
        if let strip = activeStrip {
            strip.layer.removeAllAnimations()
            strip.removeFromSuperview()
            activeStrip = nil
        }
        CATransaction.commit()
    }

    func capturePresentedSnapshot(in region: CGRect) -> PanelSnapshot? {
        guard let strip = activeStrip,
              bounds.width > 0,
              bounds.height > 0,
              region.width > 0,
              region.height > 0 else {
            return nil
        }
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = window?.screen.scale ?? traitCollection.displayScale
        if format.scale <= 0 { format.scale = 1 }
        format.opaque = true
        format.preferredRange = .standard
        let backdrop = resolvedBackdropColor()
        let renderer = UIGraphicsImageRenderer(size: region.size, format: format)
        let image = renderer.image { ctx in
            backdrop.setFill()
            ctx.fill(CGRect(origin: .zero, size: region.size))
            ctx.cgContext.translateBy(x: -region.origin.x, y: -region.origin.y)
            renderPresentedLayer(strip.layer, in: ctx.cgContext)
        }
        return PanelSnapshot(image: image, size: region.size)
    }

    private func renderPresentedLayer(_ layer: CALayer, in ctx: CGContext) {
        let pres = layer.presentation() ?? layer
        guard !pres.isHidden, pres.opacity > 0.001 else { return }
        ctx.saveGState()
        ctx.setAlpha(CGFloat(pres.opacity))
        ctx.translateBy(x: pres.position.x, y: pres.position.y)
        ctx.concatenate(pres.affineTransform())
        ctx.translateBy(
            x: -pres.bounds.size.width * pres.anchorPoint.x - pres.bounds.origin.x,
            y: -pres.bounds.size.height * pres.anchorPoint.y - pres.bounds.origin.y
        )
        if layer === activeStrip?.layer,
           let outgoing = activeParallaxOutgoingViewForTesting,
           let incoming = activeParallaxIncomingViewForTesting {
            renderPresentedLayer(outgoing.layer, in: ctx)
            renderPresentedLayer(incoming.layer, in: ctx)
        } else {
            pres.render(in: ctx)
        }
        ctx.restoreGState()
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

    private struct OwnedPreviewProvider {
        let ownerID: ObjectIdentifier?
        let provider: (PeriodDirection) -> PanelSnapshot?
    }

    private enum DragTargetKind: Equatable {
        case step(direction: PeriodDirection, swipe: SwipeDirection)
        case boundary(swipe: SwipeDirection)
    }

    private struct InteractiveDragSession {
        var currentSnapshots: [PanelId: PanelSnapshot] = [:]
        var previewCache: [PeriodDirection: [PanelId: PanelSnapshot]] = [:]
        var mountedKind: DragTargetKind?
        var mountedSlideDeltaY: CGFloat = 0
        var lastTranslationY: CGFloat = 0
        var didFireBoundaryHaptic: Bool = false
    }

    @ObservationIgnored public var dualPaneAxis: DualPaneLayoutAxis = .vertical
    @ObservationIgnored public var chartSkin: AppChartSkin = .default {
        didSet { hostView?.chartSkin = chartSkin }
    }
    @ObservationIgnored public var feelConfigProvider: @MainActor () -> PeriodSwipeFeelConfig = {
        PeriodSwipeLabPreferences.currentConfig()
    }
    @ObservationIgnored public var hapticsSink: (any PeriodSwipeHapticsSink)?
    @ObservationIgnored internal private(set) var generation: UInt64 = 0
    @ObservationIgnored internal private(set) var isAnimating: Bool = false
    @ObservationIgnored internal private(set) var activeStripSpec: PeriodConveyorStripSpec?
    @ObservationIgnored internal private(set) var activeBoundaryBounceSpec: PeriodBoundaryBounceSpec?
    @ObservationIgnored internal private(set) var activeHorizontalStripSpec: PeriodConveyorHorizontalDualStripSpec?
    @ObservationIgnored internal private(set) var activeHorizontalBoundaryBounceSpec: PeriodConveyorHorizontalDualBounceSpec?
    @ObservationIgnored private var preSwitchProviders: [PanelId: OwnedSnapshotProvider] = [:]
    @ObservationIgnored private var postSwitchProviders: [PanelId: OwnedSnapshotProvider] = [:]
    @ObservationIgnored private var previewProviders: [PanelId: OwnedPreviewProvider] = [:]
    @ObservationIgnored private var dragSession: InteractiveDragSession?
    @ObservationIgnored private weak var hostView: PeriodConveyorHostView?
    @ObservationIgnored private let isReduceMotionEnabled: @MainActor () -> Bool
    @ObservationIgnored private lazy var defaultHapticsSink: SystemPeriodSwipeHapticsSink = SystemPeriodSwipeHapticsSink()

    public init(isReduceMotionEnabled: @escaping @MainActor () -> Bool = { UIAccessibility.isReduceMotionEnabled }) {
        self.isReduceMotionEnabled = isReduceMotionEnabled
    }

    internal func attachHostView(_ view: PeriodConveyorHostView) {
        if hostView !== view {
            hostView?.cancelAnimation()
            hostView = view
        }
        view.chartSkin = chartSkin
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

    public func registerPreviewSnapshotProvider(
        for panel: PanelId,
        owner: AnyObject? = nil,
        provider: @escaping (PeriodDirection) -> PanelSnapshot?
    ) {
        previewProviders[panel] = OwnedPreviewProvider(
            ownerID: owner.map(ObjectIdentifier.init),
            provider: provider
        )
    }

    public func unregisterSnapshotProviders(for panel: PanelId, owner: AnyObject? = nil) {
        guard let owner else {
            preSwitchProviders.removeValue(forKey: panel)
            postSwitchProviders.removeValue(forKey: panel)
            previewProviders.removeValue(forKey: panel)
            return
        }
        let ownerID = ObjectIdentifier(owner)
        if preSwitchProviders[panel]?.ownerID == ownerID {
            preSwitchProviders.removeValue(forKey: panel)
        }
        if postSwitchProviders[panel]?.ownerID == ownerID {
            postSwitchProviders.removeValue(forKey: panel)
        }
        if previewProviders[panel]?.ownerID == ownerID {
            previewProviders.removeValue(forKey: panel)
        }
    }

    public func cancelTransition() {
        generation &+= 1
        isAnimating = false
        dragSession = nil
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
            let current = engine.period(of: visible)
            return SessionPeriodPlanner.stepSingle(
                current: current,
                direction: direction,
                order: engine.sessionPeriodOrder,
                allCandles: engine.allCandles
            ) != nil
        case .multiGrid(let template):
            return SessionPeriodPlanner.stepMultiGrid(
                template: template,
                windowStartIndex: engine.multiGridWindowStartIndex,
                direction: direction,
                order: engine.sessionPeriodOrder,
                allCandles: engine.allCandles
            ) != nil
        }
    }

    // MARK: - Discrete Animated Switch (Schemes 1 / 2 / 3 / 5)

    public func performAnimatedSwitch(
        swipe: SwipeDirection,
        engine: TrainingEngine,
        velocityY: CGFloat = 0
    ) {
        dragSession = nil
        let config = feelConfigProvider()
        let profile = config.animationProfile(velocityY: velocityY)
        let dir = periodDirection(for: swipe)
        guard canStep(direction: dir, engine: engine) else {
            performBoundaryBounce(swipe: swipe, engine: engine, velocityY: velocityY, config: config, profile: profile)
            return
        }
        guard !isReduceMotionEnabled() else {
            cancelTransition()
            engine.switchPeriodCombo(direction: dir)
            emitCommitHaptic(config: config)
            return
        }

        // 先递增令牌令旧异步完成回调失效，但不立刻清空 activeStrip，交由下方原子替换以免闪烁。
        generation &+= 1

        let mode = engine.paneMode
        if mode == .dual, dualPaneAxis == .horizontal {
            performHorizontalDualSwitch(swipe: swipe, direction: dir, engine: engine, velocityY: velocityY, config: config, profile: profile)
            return
        }

        let exitingSnap = captureExitingSnapshot(mode: mode, swipe: swipe)
        let beforePeriods = mode.visiblePanels.map { engine.period(of: $0) }
        let beforeWindowStart = engine.multiGridWindowStartIndex
        engine.switchPeriodCombo(direction: dir)
        let afterPeriods = engine.paneMode.visiblePanels.map { engine.period(of: $0) }
        let changed = (engine.paneMode != mode)
            || (afterPeriods != beforePeriods)
            || (engine.multiGridWindowStartIndex != beforeWindowStart)
        guard changed, let exitingSnap else {
            cancelTransition()
            return
        }
        emitCommitHaptic(config: config)

        guard let payload = capturePostSwitchPayload(mode: mode, swipe: swipe, exiting: exitingSnap) else {
            cancelTransition()
            return
        }
        let dividerHeight = resolvedDividerHeight(
            paneMode: mode,
            upperHeight: payload.upperHeight,
            lowerHeight: payload.lowerHeight
        )
        let spec: PeriodConveyorStripSpec?
        if case .multiGrid(let template) = mode {
            let containerSize: CGSize
            if let hostView, hostView.bounds.width > 0, hostView.bounds.height > 0 {
                containerSize = hostView.bounds.size
            } else {
                containerSize = CGSize(
                    width: max(1, payload.images.values.map(\.size.width).max() ?? 1),
                    height: template == .grid2x1
                        ? (payload.upperHeight + dividerHeight + payload.lowerHeight)
                        : payload.upperHeight
                )
            }
            spec = PeriodSwipeMultiGridLayout.makeMultiGridStripSpec(
                template: template,
                swipe: swipe,
                containerSize: containerSize,
                reduceMotion: false,
                velocityY: velocityY,
                animationProfile: profile,
                upperRowHeight: template == .grid2x1 ? payload.upperHeight : nil,
                lowerRowHeight: template == .grid2x1 ? payload.lowerHeight : nil,
                dividerHeight: dividerHeight
            )
        } else {
            spec = PeriodSwipeTransitionLayout.makeStripSpec(
                paneMode: mode,
                swipe: swipe,
                upperHeight: payload.upperHeight,
                lowerHeight: payload.lowerHeight,
                dividerHeight: dividerHeight,
                reduceMotion: false,
                velocityY: velocityY,
                animationProfile: profile
            )
        }
        guard let spec else {
            cancelTransition()
            return
        }

        let token = generation
        isAnimating = true
        activeStripSpec = spec
        activeBoundaryBounceSpec = nil
        activeHorizontalStripSpec = nil
        activeHorizontalBoundaryBounceSpec = nil

        hostView?.play(spec: spec, swipe: swipe, images: payload.images, velocityY: velocityY, token: token) { [weak self] finishedToken in
            self?.completeTransition(forToken: finishedToken)
        }
    }

    // MARK: - Interactive Vertical Drag (Scheme 4)

    public func handleVerticalDragEmission(_ emission: VerticalDragEmission, engine: TrainingEngine) {
        switch emission {
        case .updated(let translationY, let velocityY):
            updateInteractiveDrag(translationY: translationY, velocityY: velocityY, engine: engine)
        case .ended(let translationY, let velocityY):
            endInteractiveDrag(translationY: translationY, velocityY: velocityY, engine: engine)
        case .cancelled:
            cancelInteractiveDrag()
        }
    }

    public func updateInteractiveDrag(
        translationY: CGFloat,
        velocityY: CGFloat,
        engine: TrainingEngine
    ) {
        let config = feelConfigProvider()
        guard !isReduceMotionEnabled() else {
            var session = dragSession ?? InteractiveDragSession()
            session.lastTranslationY = translationY
            dragSession = session
            return
        }

        var session = dragSession ?? InteractiveDragSession()
        session.lastTranslationY = translationY
        let effectiveTY = translationY == 0 ? (session.mountedKind.map {
            switch $0 {
            case .step(_, let swipe), .boundary(let swipe): return swipe == .up ? -0.1 : 0.1
            }
        } ?? -0.1) : translationY
        let swipe: SwipeDirection = effectiveTY < 0 ? .up : .down
        let dir = periodDirection(for: swipe)
        let hasTarget = canStep(direction: dir, engine: engine)

        if session.currentSnapshots.isEmpty {
            session.currentSnapshots = captureVisibleSnapshots(paneMode: engine.paneMode)
        }
        let containerHeight = resolvedDragContainerHeight(paneMode: engine.paneMode, snapshots: session.currentSnapshots)

        let desiredKind: DragTargetKind = hasTarget ? .step(direction: dir, swipe: swipe) : .boundary(swipe: swipe)
        if session.mountedKind != desiredKind {
            generation &+= 1
            activeBoundaryBounceSpec = nil
            activeHorizontalBoundaryBounceSpec = nil
            activeStripSpec = nil
            activeHorizontalStripSpec = nil

            if hasTarget {
                let targetSnaps = session.previewCache[dir] ?? capturePreviewSnapshots(direction: dir, paneMode: engine.paneMode)
                if let targetSnaps {
                    session.previewCache[dir] = targetSnaps
                }
                if let targetSnaps, mountInteractiveStepStrip(
                    swipe: swipe,
                    paneMode: engine.paneMode,
                    current: session.currentSnapshots,
                    target: targetSnaps,
                    profile: config.animationProfile(velocityY: velocityY),
                    outSlideDeltaY: &session.mountedSlideDeltaY
                ) {
                    session.mountedKind = desiredKind
                } else {
                    session.mountedKind = nil
                }
            } else {
                if mountInteractiveBoundaryStrip(
                    swipe: swipe,
                    paneMode: engine.paneMode,
                    current: session.currentSnapshots,
                    profile: config.animationProfile(velocityY: velocityY)
                ) {
                    session.mountedSlideDeltaY = 0
                    session.mountedKind = desiredKind
                } else {
                    session.mountedKind = nil
                }
            }
        }

        if hasTarget {
            let clamped = clampInteractiveTranslation(translationY, targetSlideDeltaY: session.mountedSlideDeltaY)
            hostView?.updateInteractiveTranslation(clamped)
        } else {
            if !session.didFireBoundaryHaptic && abs(translationY) >= 14 {
                emitBoundaryHaptic(config: config)
                session.didFireBoundaryHaptic = true
            }
            let damped = PeriodSwipeInteractivePhysics.effectiveDragOffset(
                translationY: translationY,
                hasTargetForDragDirection: false,
                containerHeight: containerHeight
            )
            hostView?.updateInteractiveTranslation(damped)
        }

        dragSession = session
    }

    public func endInteractiveDrag(
        translationY: CGFloat,
        velocityY: CGFloat,
        engine: TrainingEngine
    ) {
        let config = feelConfigProvider()
        let session = dragSession
        let swipe: SwipeDirection
        if translationY != 0 {
            swipe = translationY < 0 ? .up : .down
        } else {
            switch session?.mountedKind {
            case .step(_, let s), .boundary(let s): swipe = s
            case .none: swipe = .up
            }
        }
        let dir = periodDirection(for: swipe)
        let hasTarget = canStep(direction: dir, engine: engine)
        let currentSnaps = session?.currentSnapshots ?? captureVisibleSnapshots(paneMode: engine.paneMode)
        let containerHeight = resolvedDragContainerHeight(paneMode: engine.paneMode, snapshots: currentSnaps)

        let shouldCommit = PeriodSwipeInteractivePhysics.shouldCommitRelease(
            translationY: translationY,
            velocityY: velocityY,
            containerHeight: containerHeight,
            hasTargetForCandidateDirection: hasTarget
        )

        guard !isReduceMotionEnabled() else {
            dragSession = nil
            if shouldCommit {
                engine.switchPeriodCombo(direction: dir)
                emitCommitHaptic(config: config)
            }
            return
        }

        let targetDelta: CGFloat
        if shouldCommit {
            engine.switchPeriodCombo(direction: dir)
            emitCommitHaptic(config: config)
            targetDelta = (session?.mountedKind == .step(direction: dir, swipe: swipe) && session?.mountedSlideDeltaY != 0)
                ? (session?.mountedSlideDeltaY ?? 0)
                : (swipe == .up ? -containerHeight : containerHeight)
        } else {
            targetDelta = 0
        }

        guard hostView?.activeStripViewForTesting != nil else {
            dragSession = nil
            return
        }

        generation &+= 1
        let token = generation
        isAnimating = true
        dragSession = nil

        let baseProfile = config.animationProfile(velocityY: velocityY)
        let profile: PeriodSwipeAnimationProfile
        if case .multiGrid(let template) = engine.paneMode,
           template != .grid2x1,
           hasTarget,
           shouldCommit {
            profile = PeriodSwipeMultiGridLayout.pacedAnimationProfile(baseProfile, travelDistance: containerHeight)
        } else {
            profile = baseProfile
        }
        hostView?.animateInteractiveSettle(
            toValue: targetDelta,
            velocityY: velocityY,
            profile: profile,
            token: token
        ) { [weak self] finishedToken in
            self?.completeTransition(forToken: finishedToken)
        }
    }

    public func cancelInteractiveDrag() {
        cancelTransition()
    }

    // MARK: - Private Conveyor & Preview Builders

    private func performBoundaryBounce(
        swipe: SwipeDirection,
        engine: TrainingEngine,
        velocityY: CGFloat,
        config: PeriodSwipeFeelConfig,
        profile: PeriodSwipeAnimationProfile
    ) {
        guard !isReduceMotionEnabled() else {
            cancelTransition()
            return
        }
        generation &+= 1

        let mode = engine.paneMode
        if mode == .dual, dualPaneAxis == .horizontal {
            performHorizontalDualBoundaryBounce(swipe: swipe, velocityY: velocityY, config: config, profile: profile)
            return
        }
        let images: [PeriodConveyorSlotRole: UIImage]
        let upperHeight: CGFloat
        let lowerHeight: CGFloat

        switch mode {
        case .dual:
            guard let upperSnap = preSwitchProviders[.upper]?.provider(),
                  let lowerSnap = preSwitchProviders[.lower]?.provider() else {
                cancelTransition()
                return
            }
            images = [.currentUpper: upperSnap.image, .currentLower: lowerSnap.image]
            upperHeight = upperSnap.size.height
            lowerHeight = lowerSnap.size.height
        case .single(let visible):
            guard let singleSnap = preSwitchProviders[visible]?.provider() else {
                cancelTransition()
                return
            }
            images = [.currentSingle: singleSnap.image]
            upperHeight = (visible == .lower) ? 0 : singleSnap.size.height
            lowerHeight = (visible == .lower) ? singleSnap.size.height : 0
        case .multiGrid(let template):
            guard let slotSnaps = collectMultiGridSnapshots(template: template, from: preSwitchProviders),
                  let gridSnap = composeMultiGridSnapshot(template: template, snapshots: slotSnaps) else {
                cancelTransition()
                return
            }
            images = [.currentSingle: gridSnap.image]
            upperHeight = gridSnap.size.height
            lowerHeight = 0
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
            velocityY: velocityY,
            animationProfile: profile
        ) else {
            cancelTransition()
            return
        }

        emitBoundaryHaptic(config: config)
        let token = generation
        isAnimating = true
        activeStripSpec = nil
        activeBoundaryBounceSpec = spec
        activeHorizontalStripSpec = nil
        activeHorizontalBoundaryBounceSpec = nil

        hostView?.playBoundaryBounce(spec: spec, images: images, token: token) { [weak self] finishedToken in
            self?.completeTransition(forToken: finishedToken)
        }
    }

    private func captureExitingSnapshot(mode: PaneDisplayMode, swipe: SwipeDirection) -> PanelSnapshot? {
        if let inFlight = captureInFlightExitingSnapshot(mode: mode, swipe: swipe) {
            return inFlight
        }
        switch (mode, swipe) {
        case (.dual, .up), (.multiGrid(.grid2x1), .up):
            return preSwitchProviders[.upper]?.provider()
        case (.dual, .down), (.multiGrid(.grid2x1), .down):
            return preSwitchProviders[.lower]?.provider()
        case (.single(let visible), _):
            return preSwitchProviders[visible]?.provider()
        case (.multiGrid(let template), _):
            guard let slotSnaps = collectMultiGridSnapshots(template: template, from: preSwitchProviders) else {
                return nil
            }
            return composeMultiGridSnapshot(template: template, snapshots: slotSnaps)
        }
    }

    private func captureInFlightExitingSnapshot(mode: PaneDisplayMode, swipe: SwipeDirection) -> PanelSnapshot? {
        guard let hostView,
              hostView.activeStripViewForTesting != nil,
              hostView.bounds.width > 0,
              hostView.bounds.height > 0 else {
            return nil
        }
        let region: CGRect
        switch (mode, swipe) {
        case (.dual, .up), (.multiGrid(.grid2x1), .up):
            let upperH = activeStripSpec?.slots.first(where: { $0.role == .newUpper })?.height
                ?? activeBoundaryBounceSpec?.slots.first(where: { $0.role == .currentUpper })?.height
                ?? max(1, (hostView.bounds.height - 1) / 2)
            region = CGRect(x: 0, y: 0, width: hostView.bounds.width, height: min(hostView.bounds.height, upperH))
        case (.dual, .down), (.multiGrid(.grid2x1), .down):
            let lowerH = activeStripSpec?.slots.first(where: { $0.role == .newLower })?.height
                ?? activeBoundaryBounceSpec?.slots.first(where: { $0.role == .currentLower })?.height
                ?? max(1, (hostView.bounds.height - 1) / 2)
            let clampedH = min(hostView.bounds.height, lowerH)
            region = CGRect(x: 0, y: max(0, hostView.bounds.height - clampedH), width: hostView.bounds.width, height: clampedH)
        case (.single(_), _), (.multiGrid(_), _):
            region = CGRect(origin: .zero, size: hostView.bounds.size)
        }
        return hostView.capturePresentedSnapshot(in: region)
    }

    private func captureInFlightHorizontalExitingSnapshots() -> (left: PanelSnapshot, right: PanelSnapshot)? {
        guard let hostView,
              hostView.activeStripViewForTesting != nil,
              hostView.bounds.width > 0,
              hostView.bounds.height > 0 else {
            return nil
        }
        let leftW = activeHorizontalStripSpec?.slots.first(where: { $0.role == .newUpper })?.frame.width
            ?? activeHorizontalBoundaryBounceSpec?.slots.first(where: { $0.role == .currentUpper })?.frame.width
            ?? max(1, (hostView.bounds.width - 1) / 2)
        let rightW = activeHorizontalStripSpec?.slots.first(where: { $0.role == .newLower })?.frame.width
            ?? activeHorizontalBoundaryBounceSpec?.slots.first(where: { $0.role == .currentLower })?.frame.width
            ?? max(1, (hostView.bounds.width - 1) / 2)
        let clampedLeft = min(hostView.bounds.width, leftW)
        let clampedRight = min(hostView.bounds.width, rightW)
        guard let left = hostView.capturePresentedSnapshot(
            in: CGRect(x: 0, y: 0, width: clampedLeft, height: hostView.bounds.height)
        ), let right = hostView.capturePresentedSnapshot(
            in: CGRect(x: max(0, hostView.bounds.width - clampedRight), y: 0, width: clampedRight, height: hostView.bounds.height)
        ) else {
            return nil
        }
        return (left, right)
    }

    private func capturePostSwitchPayload(
        mode: PaneDisplayMode,
        swipe: SwipeDirection,
        exiting: PanelSnapshot
    ) -> (images: [PeriodConveyorSlotRole: UIImage], upperHeight: CGFloat, lowerHeight: CGFloat)? {
        switch mode {
        case .dual, .multiGrid(.grid2x1):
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
                upperHeight: (visible == .lower) ? 0 : newSingle.size.height,
                lowerHeight: (visible == .lower) ? newSingle.size.height : 0
            )
        case .multiGrid(let template):
            guard let slotSnaps = collectMultiGridSnapshots(template: template, from: postSwitchProviders),
                  let entering = composeMultiGridSnapshot(template: template, snapshots: slotSnaps) else {
                return nil
            }
            return (
                images: [.exitingSingle: exiting.image, .newSingle: entering.image],
                upperHeight: entering.size.height,
                lowerHeight: 0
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
        velocityY: CGFloat,
        config: PeriodSwipeFeelConfig,
        profile: PeriodSwipeAnimationProfile
    ) {
        let inFlightPair = captureInFlightHorizontalExitingSnapshots()
        let oldLeft = inFlightPair?.left ?? preSwitchProviders[.upper]?.provider()
        let oldRight = inFlightPair?.right ?? preSwitchProviders[.lower]?.provider()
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
        emitCommitHaptic(config: config)

        let panelHeight = min(oldLeft.size.height, oldRight.size.height, newLeft.size.height, newRight.size.height)
        let dividerWidth = resolvedDividerWidth(leftWidth: newLeft.size.width, rightWidth: newRight.size.width)
        guard let spec = PeriodSwipeTransitionLayout.makeHorizontalDualStripSpec(
            swipe: swipe,
            leftWidth: newLeft.size.width,
            rightWidth: newRight.size.width,
            panelHeight: panelHeight,
            dividerWidth: dividerWidth,
            reduceMotion: false,
            velocityY: velocityY,
            animationProfile: profile
        ) else {
            cancelTransition()
            return
        }

        let images: [PeriodConveyorSlotRole: UIImage] = [
            .exitingUpper: oldLeft.image,
            .exitingLower: oldRight.image,
            .newUpper: newLeft.image,
            .newLower: newRight.image
        ]

        let token = generation
        isAnimating = true
        activeStripSpec = nil
        activeBoundaryBounceSpec = nil
        activeHorizontalStripSpec = spec
        activeHorizontalBoundaryBounceSpec = nil

        hostView?.playHorizontalDual(spec: spec, swipe: swipe, images: images, velocityY: velocityY, token: token) { [weak self] finishedToken in
            self?.completeTransition(forToken: finishedToken)
        }
    }

    private func performHorizontalDualBoundaryBounce(
        swipe: SwipeDirection,
        velocityY: CGFloat,
        config: PeriodSwipeFeelConfig,
        profile: PeriodSwipeAnimationProfile
    ) {
        guard let leftSnap = preSwitchProviders[.upper]?.provider(),
              let rightSnap = preSwitchProviders[.lower]?.provider() else {
            cancelTransition()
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
            velocityY: velocityY,
            animationProfile: profile
        ) else {
            cancelTransition()
            return
        }

        emitBoundaryHaptic(config: config)
        let images: [PeriodConveyorSlotRole: UIImage] = [
            .currentUpper: leftSnap.image,
            .currentLower: rightSnap.image
        ]

        let token = generation
        isAnimating = true
        activeStripSpec = nil
        activeBoundaryBounceSpec = nil
        activeHorizontalStripSpec = nil
        activeHorizontalBoundaryBounceSpec = spec

        hostView?.playHorizontalDualBoundaryBounce(spec: spec, images: images, token: token) { [weak self] finishedToken in
            self?.completeTransition(forToken: finishedToken)
        }
    }

    private func captureVisibleSnapshots(paneMode: PaneDisplayMode) -> [PanelId: PanelSnapshot] {
        var result: [PanelId: PanelSnapshot] = [:]
        switch paneMode {
        case .dual:
            if let u = preSwitchProviders[.upper]?.provider() { result[.upper] = u }
            if let l = preSwitchProviders[.lower]?.provider() { result[.lower] = l }
        case .single(let visible):
            if let s = preSwitchProviders[visible]?.provider() { result[visible] = s }
        case .multiGrid(let template):
            for slot in template.panelIds {
                if let snap = preSwitchProviders[slot]?.provider() {
                    result[slot] = snap
                }
            }
        }
        return result
    }

    private func capturePreviewSnapshots(direction: PeriodDirection, paneMode: PaneDisplayMode) -> [PanelId: PanelSnapshot]? {
        var result: [PanelId: PanelSnapshot] = [:]
        switch paneMode {
        case .dual:
            guard let u = previewProviders[.upper]?.provider(direction),
                  let l = previewProviders[.lower]?.provider(direction) else {
                return nil
            }
            result[.upper] = u
            result[.lower] = l
        case .single(let visible):
            guard let s = previewProviders[visible]?.provider(direction) else {
                return nil
            }
            result[visible] = s
        case .multiGrid(let template):
            for slot in template.panelIds {
                guard let snap = previewProviders[slot]?.provider(direction) else {
                    return nil
                }
                result[slot] = snap
            }
        }
        return result
    }

    private func mountInteractiveStepStrip(
        swipe: SwipeDirection,
        paneMode: PaneDisplayMode,
        current: [PanelId: PanelSnapshot],
        target: [PanelId: PanelSnapshot],
        profile: PeriodSwipeAnimationProfile,
        outSlideDeltaY: inout CGFloat
    ) -> Bool {
        if paneMode == .dual, dualPaneAxis == .horizontal {
            guard let oldLeft = current[.upper],
                  let oldRight = current[.lower],
                  let newLeft = target[.upper],
                  let newRight = target[.lower] else {
                return false
            }
            let panelHeight = min(oldLeft.size.height, oldRight.size.height, newLeft.size.height, newRight.size.height)
            let dividerWidth = resolvedDividerWidth(leftWidth: oldLeft.size.width, rightWidth: oldRight.size.width)
            guard let spec = PeriodSwipeTransitionLayout.makeHorizontalDualStripSpec(
                swipe: swipe,
                leftWidth: oldLeft.size.width,
                rightWidth: oldRight.size.width,
                panelHeight: panelHeight,
                dividerWidth: dividerWidth,
                reduceMotion: false,
                animationProfile: profile
            ) else {
                return false
            }
            let images: [PeriodConveyorSlotRole: UIImage] = [
                .exitingUpper: oldLeft.image,
                .exitingLower: oldRight.image,
                .newUpper: newLeft.image,
                .newLower: newRight.image
            ]
            outSlideDeltaY = spec.slideDeltaY
            activeHorizontalStripSpec = spec
            return hostView?.mountInteractiveHorizontalDualStrip(spec: spec, images: images) ?? false
        }

        switch paneMode {
        case .dual, .multiGrid(.grid2x1):
            guard let oldUpper = current[.upper],
                  let oldLower = current[.lower],
                  let newUpper = target[.upper],
                  let newLower = target[.lower] else {
                return false
            }
            let dividerHeight = resolvedDividerHeight(paneMode: paneMode, upperHeight: oldUpper.size.height, lowerHeight: oldLower.size.height)
            guard let spec = PeriodSwipeTransitionLayout.makeStripSpec(
                paneMode: .dual,
                swipe: swipe,
                upperHeight: oldUpper.size.height,
                lowerHeight: oldLower.size.height,
                dividerHeight: dividerHeight,
                reduceMotion: false,
                animationProfile: profile
            ) else {
                return false
            }
            let exitingRole: PeriodConveyorSlotRole = (swipe == .up) ? .exitingUpper : .exitingLower
            let exitingSnap = (swipe == .up) ? oldUpper : oldLower
            let images: [PeriodConveyorSlotRole: UIImage] = [
                exitingRole: exitingSnap.image,
                .newUpper: newUpper.image,
                .newLower: newLower.image
            ]
            outSlideDeltaY = spec.slideDeltaY
            activeStripSpec = spec
            return hostView?.mountInteractiveStrip(spec: spec, images: images) ?? false
        case .single(let visible):
            guard let oldSingle = current[visible],
                  let newSingle = target[visible] else {
                return false
            }
            guard let spec = PeriodSwipeTransitionLayout.makeStripSpec(
                paneMode: .single(visible),
                swipe: swipe,
                upperHeight: (visible == .lower) ? 0 : oldSingle.size.height,
                lowerHeight: (visible == .lower) ? oldSingle.size.height : 0,
                dividerHeight: 0,
                reduceMotion: false,
                animationProfile: profile
            ) else {
                return false
            }
            let images: [PeriodConveyorSlotRole: UIImage] = [
                .exitingSingle: oldSingle.image,
                .newSingle: newSingle.image
            ]
            outSlideDeltaY = spec.slideDeltaY
            activeStripSpec = spec
            return hostView?.mountInteractiveStrip(spec: spec, images: images) ?? false
        case .multiGrid(let template):
            guard let oldGrid = composeMultiGridSnapshot(template: template, snapshots: current),
                  let newGrid = composeMultiGridSnapshot(template: template, snapshots: target),
                  let spec = PeriodSwipeMultiGridLayout.makeMultiGridStripSpec(
                    template: template,
                    swipe: swipe,
                    containerSize: oldGrid.size,
                    reduceMotion: false,
                    animationProfile: profile
                  ) else {
                return false
            }
            let images: [PeriodConveyorSlotRole: UIImage] = [
                .exitingSingle: oldGrid.image,
                .newSingle: newGrid.image
            ]
            outSlideDeltaY = spec.slideDeltaY
            activeStripSpec = spec
            return hostView?.mountInteractiveStrip(spec: spec, images: images) ?? false
        }
    }

    private func mountInteractiveBoundaryStrip(
        swipe: SwipeDirection,
        paneMode: PaneDisplayMode,
        current: [PanelId: PanelSnapshot],
        profile: PeriodSwipeAnimationProfile
    ) -> Bool {
        if paneMode == .dual, dualPaneAxis == .horizontal {
            guard let left = current[.upper], let right = current[.lower] else { return false }
            let panelHeight = min(left.size.height, right.size.height)
            let dividerWidth = resolvedDividerWidth(leftWidth: left.size.width, rightWidth: right.size.width)
            guard let spec = PeriodSwipeTransitionLayout.makeHorizontalDualBounceSpec(
                swipe: swipe,
                leftWidth: left.size.width,
                rightWidth: right.size.width,
                panelHeight: panelHeight,
                dividerWidth: dividerWidth,
                reduceMotion: false,
                animationProfile: profile
            ) else {
                return false
            }
            activeHorizontalBoundaryBounceSpec = spec
            return hostView?.mountInteractiveHorizontalDualBoundaryBackdrop(
                spec: spec,
                images: [.currentUpper: left.image, .currentLower: right.image]
            ) ?? false
        }

        let images: [PeriodConveyorSlotRole: UIImage]
        let upperH: CGFloat
        let lowerH: CGFloat
        switch paneMode {
        case .dual:
            guard let u = current[.upper], let l = current[.lower] else { return false }
            images = [.currentUpper: u.image, .currentLower: l.image]
            upperH = u.size.height
            lowerH = l.size.height
        case .single(let visible):
            guard let s = current[visible] else { return false }
            images = [.currentSingle: s.image]
            upperH = (visible == .lower) ? 0 : s.size.height
            lowerH = (visible == .lower) ? s.size.height : 0
        case .multiGrid(let template):
            guard let gridSnap = composeMultiGridSnapshot(template: template, snapshots: current) else {
                return false
            }
            images = [.currentSingle: gridSnap.image]
            upperH = gridSnap.size.height
            lowerH = 0
        }
        let dividerH = resolvedDividerHeight(paneMode: paneMode, upperHeight: upperH, lowerHeight: lowerH)
        guard let spec = PeriodSwipeTransitionLayout.makeBoundaryBounceSpec(
            paneMode: paneMode,
            swipe: swipe,
            upperHeight: upperH,
            lowerHeight: lowerH,
            dividerHeight: dividerH,
            reduceMotion: false,
            animationProfile: profile
        ) else {
            return false
        }
        activeBoundaryBounceSpec = spec
        return hostView?.mountInteractiveBoundaryBackdrop(spec: spec, images: images) ?? false
    }

    private func clampInteractiveTranslation(_ translationY: CGFloat, targetSlideDeltaY: CGFloat) -> CGFloat {
        guard targetSlideDeltaY != 0 else { return translationY }
        if targetSlideDeltaY < 0 {
            return max(targetSlideDeltaY, min(0, translationY))
        }
        return min(targetSlideDeltaY, max(0, translationY))
    }

    private func resolvedDragContainerHeight(paneMode: PaneDisplayMode, snapshots: [PanelId: PanelSnapshot]) -> CGFloat {
        if let hostView, hostView.bounds.height > 0 {
            return hostView.bounds.height
        }
        switch paneMode {
        case .dual:
            let u = snapshots[.upper]?.size.height ?? 0
            let l = snapshots[.lower]?.size.height ?? 0
            let sum = dualPaneAxis == .horizontal ? max(u, l) : (u + l)
            return sum > 0 ? sum : 300
        case .single(let visible):
            return max(snapshots[visible]?.size.height ?? 300, 1)
        case .multiGrid(let template):
            let fallback = snapshots.values.map(\.size.height).max() ?? 100
            return max(fallback * CGFloat(template.rows), 1)
        }
    }

    private func collectMultiGridSnapshots(
        template: MultiGridTemplate,
        from providers: [PanelId: OwnedSnapshotProvider]
    ) -> [PanelId: PanelSnapshot]? {
        var collected: [PanelId: PanelSnapshot] = [:]
        collected.reserveCapacity(template.cellCount)
        for slot in template.panelIds {
            guard let snap = providers[slot]?.provider() else {
                return nil
            }
            collected[slot] = snap
        }
        return collected
    }

    private func composeMultiGridSnapshot(
        template: MultiGridTemplate,
        snapshots: [PanelId: PanelSnapshot]
    ) -> PanelSnapshot? {
        let panels = template.panelIds
        guard panels.allSatisfy({ snapshots[$0] != nil }) else { return nil }
        let sampleImageScale = panels.lazy.compactMap { snapshots[$0]?.image.scale }.first ?? 2.0
        let scale = max(1.0, hostView?.traitCollection.displayScale ?? sampleImageScale)
        let dividerWidth: CGFloat = 1.0 / scale
        let containerSize: CGSize
        if let hostView,
           hostView.bounds.width.isFinite, hostView.bounds.height.isFinite,
           hostView.bounds.width > 0, hostView.bounds.height > 0 {
            containerSize = hostView.bounds.size
        } else {
            let sample = panels.lazy.compactMap { snapshots[$0]?.size }.first ?? .zero
            guard sample.width.isFinite, sample.height.isFinite,
                  sample.width > 0, sample.height > 0 else {
                return nil
            }
            let totalHDivider = CGFloat(max(0, template.columns - 1)) * dividerWidth
            let totalVDivider = CGFloat(max(0, template.rows - 1)) * dividerWidth
            containerSize = CGSize(
                width: sample.width * CGFloat(template.columns) + totalHDivider,
                height: sample.height * CGFloat(template.rows) + totalVDivider
            )
        }
        let frames = PeriodSwipeMultiGridLayout.cellFrames(
            template: template,
            containerSize: containerSize,
            dividerWidth: dividerWidth
        )
        guard !frames.isEmpty else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.opaque = true
        format.scale = scale
        let renderer = UIGraphicsImageRenderer(size: containerSize, format: format)
        let image = renderer.image { ctx in
            UIColor.separator.setFill()
            ctx.fill(CGRect(origin: .zero, size: containerSize))
            for slot in panels {
                if let snap = snapshots[slot], let rect = frames[slot] {
                    snap.image.draw(in: rect)
                }
            }
        }
        return PanelSnapshot(image: image, size: containerSize)
    }

    private func emitCommitHaptic(config: PeriodSwipeFeelConfig) {
        guard config.effectiveHapticsEnabled else { return }
        (hapticsSink ?? defaultHapticsSink).triggerCommitFeedback(for: config.preset)
    }

    private func emitBoundaryHaptic(config: PeriodSwipeFeelConfig) {
        guard config.effectiveHapticsEnabled else { return }
        (hapticsSink ?? defaultHapticsSink).triggerBoundaryFeedback(for: config.preset)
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
        guard paneMode == .dual || paneMode == .multiGrid(.grid2x1),
              upperHeight > 0, lowerHeight > 0 else { return 0 }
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
