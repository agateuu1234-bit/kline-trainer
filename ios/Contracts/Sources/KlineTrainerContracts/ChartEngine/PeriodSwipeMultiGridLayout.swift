import CoreGraphics
import Foundation

/// Explicit 2-row height metrics passed when animating `.grid2x1` via the 2-row conveyor strip.
public struct MultiGridDualRowMetrics: Equatable, Sendable {
    public let upperHeight: CGFloat
    public let lowerHeight: CGFloat
    public let dividerHeight: CGFloat

    public init(upperHeight: CGFloat, lowerHeight: CGFloat, dividerHeight: CGFloat = 1) {
        self.upperHeight = upperHeight
        self.lowerHeight = lowerHeight
        self.dividerHeight = dividerHeight
    }
}

/// Velocity and animation feel overrides for multi-grid swipe strip and bounce specs.
public struct MultiGridStripMotion: Equatable, Sendable {
    public let velocityY: CGFloat
    public let animationProfile: PeriodSwipeAnimationProfile?

    public init(velocityY: CGFloat = 0, animationProfile: PeriodSwipeAnimationProfile? = nil) {
        self.velocityY = velocityY
        self.animationProfile = animationProfile
    }
}

/// Platform-independent geometry & conveyor spec builder for multi-grid (`1×1`..`3×3`) vertical period swipes.
/// Reuses `PeriodSwipeTransitionLayout` conveyor & boundary bounce curves across all 6 presets and 3 speed scales.
public enum PeriodSwipeMultiGridLayout {

    private struct GridCellMetrics {
        let columns: Int
        let cellWidth: CGFloat
        let cellHeight: CGFloat
    }

    /// Row-major cell frames matching `MultiGridChartContainer` inside a multi-grid container of `containerSize`.
    /// Fail-closed returns empty dictionary on non-finite, non-positive container or divider dimensions.
    public static func cellFrames(
        template: MultiGridTemplate,
        containerSize: CGSize,
        dividerWidth: CGFloat = 1
    ) -> [PanelId: CGRect] {
        guard let metrics = validatedCellMetrics(
            template: template,
            containerSize: containerSize,
            dividerWidth: dividerWidth
        ) else {
            return [:]
        }
        let panels = template.panelIds
        var result: [PanelId: CGRect] = [:]
        result.reserveCapacity(panels.count)
        for (idx, panel) in panels.enumerated() {
            let row = idx / metrics.columns
            let col = idx % metrics.columns
            let x = CGFloat(col) * (metrics.cellWidth + dividerWidth)
            let y = CGFloat(row) * (metrics.cellHeight + dividerWidth)
            result[panel] = CGRect(x: x, y: y, width: metrics.cellWidth, height: metrics.cellHeight)
        }
        return result
    }

    private static func validatedCellMetrics(
        template: MultiGridTemplate,
        containerSize: CGSize,
        dividerWidth: CGFloat
    ) -> GridCellMetrics? {
        guard isPositiveFinite(containerSize.width), isPositiveFinite(containerSize.height),
              dividerWidth.isFinite, dividerWidth >= 0 else {
            return nil
        }
        let cols = template.columns
        let rows = template.rows
        guard cols > 0, rows > 0 else { return nil }
        let cellWidth = (containerSize.width - CGFloat(cols - 1) * dividerWidth) / CGFloat(cols)
        let cellHeight = (containerSize.height - CGFloat(rows - 1) * dividerWidth) / CGFloat(rows)
        guard isPositiveFinite(cellWidth), isPositiveFinite(cellHeight) else { return nil }
        return GridCellMetrics(columns: cols, cellWidth: cellWidth, cellHeight: cellHeight)
    }

    private static func isPositiveFinite(_ value: CGFloat) -> Bool {
        value.isFinite && value > 0
    }

    /// Multi-grid templates translate the entire grid height (`~560-960pt`) at once rather than a single
    /// dual-pane half (`~400-450pt`). Scale non-baseline duration by travel distance so visual linear velocity
    /// (`pt/s`) stays calm and consistent with iPhone / vertical dual-pane feel.
    public static func pacedAnimationProfile(
        _ profile: PeriodSwipeAnimationProfile,
        travelDistance: CGFloat,
        referenceTravelDistance: CGFloat = 450
    ) -> PeriodSwipeAnimationProfile {
        guard profile.preset != .baseline,
              travelDistance.isFinite, travelDistance > referenceTravelDistance,
              referenceTravelDistance.isFinite, referenceTravelDistance > 0 else {
            return profile
        }
        let factor = min(2.15, max(1.0, Double(travelDistance / referenceTravelDistance)))
        let scaledTiming: PeriodSwipeTimingMode
        switch profile.timingMode {
        case .cubicBezier(let points, let duration):
            scaledTiming = .cubicBezier(points, duration: duration * factor)
        case .spring(let spec):
            scaledTiming = .spring(
                PeriodSwipeSpringSpec(
                    mass: spec.mass,
                    dampingRatio: spec.dampingRatio,
                    targetDuration: spec.targetDuration * factor,
                    maxNormalizedVelocity: spec.maxNormalizedVelocity
                )
            )
        }
        return PeriodSwipeAnimationProfile(
            preset: profile.preset,
            duration: profile.duration * factor,
            bounceDuration: profile.bounceDuration,
            timingMode: scaledTiming,
            parallax: profile.parallax,
            hapticsEnabled: profile.hapticsEnabled
        )
    }

    public static func makeMultiGridStripSpec(
        template: MultiGridTemplate,
        swipe: SwipeDirection,
        containerSize: CGSize,
        reduceMotion: Bool,
        motion: MultiGridStripMotion = .init(),
        dualRowMetrics: MultiGridDualRowMetrics? = nil
    ) -> PeriodConveyorStripSpec? {
        let dividerHeight = dualRowMetrics?.dividerHeight ?? 1
        let frames = cellFrames(template: template, containerSize: containerSize, dividerWidth: dividerHeight)
        guard !frames.isEmpty else {
            return nil
        }
        let baseProfile = motion.animationProfile ?? .baseline(velocityY: motion.velocityY)
        if template == .grid2x1,
           let upperRect = frames[.upper],
           let lowerRect = frames[.lower] {
            let resolvedUpper = resolvedPositiveHeight(dualRowMetrics?.upperHeight, fallback: upperRect.height)
            let resolvedLower = resolvedPositiveHeight(dualRowMetrics?.lowerHeight, fallback: lowerRect.height)
            return PeriodSwipeTransitionLayout.makeStripSpec(
                paneMode: .dual,
                swipe: swipe,
                upperHeight: resolvedUpper,
                lowerHeight: resolvedLower,
                dividerHeight: dividerHeight,
                reduceMotion: reduceMotion,
                velocityY: motion.velocityY,
                animationProfile: baseProfile
            )
        }
        let pacedProfile = pacedAnimationProfile(baseProfile, travelDistance: containerSize.height)
        return PeriodSwipeTransitionLayout.makeStripSpec(
            paneMode: .single(.upper),
            swipe: swipe,
            upperHeight: containerSize.height,
            lowerHeight: 0,
            dividerHeight: 0,
            reduceMotion: reduceMotion,
            velocityY: motion.velocityY,
            animationProfile: pacedProfile
        )
    }

    private static func resolvedPositiveHeight(_ explicit: CGFloat?, fallback: CGFloat) -> CGFloat {
        guard let explicit, explicit.isFinite, explicit > 0 else { return fallback }
        return explicit
    }

    public static func makeMultiGridBoundaryBounceSpec(
        template: MultiGridTemplate,
        swipe: SwipeDirection,
        containerSize: CGSize,
        reduceMotion: Bool,
        velocityY: CGFloat = 0,
        animationProfile: PeriodSwipeAnimationProfile? = nil
    ) -> PeriodBoundaryBounceSpec? {
        guard !cellFrames(template: template, containerSize: containerSize).isEmpty else {
            return nil
        }
        return PeriodSwipeTransitionLayout.makeBoundaryBounceSpec(
            paneMode: .single(.upper),
            swipe: swipe,
            upperHeight: containerSize.height,
            lowerHeight: 0,
            dividerHeight: 0,
            reduceMotion: reduceMotion,
            velocityY: velocityY,
            animationProfile: animationProfile
        )
    }
}
