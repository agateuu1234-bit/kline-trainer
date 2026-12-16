import CoreGraphics
import Foundation

/// Platform-independent geometry & conveyor spec builder for multi-grid (`1×1`..`3×3`) vertical period swipes.
/// Reuses `PeriodSwipeTransitionLayout` conveyor & boundary bounce curves across all 6 presets and 3 speed scales.
public enum PeriodSwipeMultiGridLayout {

    /// Row-major cell frames matching `MultiGridChartContainer` inside a multi-grid container of `containerSize`.
    /// Fail-closed returns empty dictionary on non-finite, non-positive container or divider dimensions.
    public static func cellFrames(
        template: MultiGridTemplate,
        containerSize: CGSize,
        dividerWidth: CGFloat = 1
    ) -> [PanelId: CGRect] {
        guard containerSize.width.isFinite, containerSize.height.isFinite,
              containerSize.width > 0, containerSize.height > 0,
              dividerWidth.isFinite, dividerWidth >= 0 else {
            return [:]
        }
        let cols = template.columns
        let rows = template.rows
        guard cols > 0, rows > 0 else { return [:] }

        let totalHDivider = CGFloat(max(0, cols - 1)) * dividerWidth
        let totalVDivider = CGFloat(max(0, rows - 1)) * dividerWidth
        let cellWidth = (containerSize.width - totalHDivider) / CGFloat(cols)
        let cellHeight = (containerSize.height - totalVDivider) / CGFloat(rows)
        guard cellWidth.isFinite, cellHeight.isFinite,
              cellWidth > 0, cellHeight > 0 else {
            return [:]
        }

        let panels = template.panelIds
        var result: [PanelId: CGRect] = [:]
        result.reserveCapacity(panels.count)
        for (idx, panel) in panels.enumerated() {
            let row = idx / cols
            let col = idx % cols
            let x = CGFloat(col) * (cellWidth + dividerWidth)
            let y = CGFloat(row) * (cellHeight + dividerWidth)
            result[panel] = CGRect(x: x, y: y, width: cellWidth, height: cellHeight)
        }
        return result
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
        velocityY: CGFloat = 0,
        animationProfile: PeriodSwipeAnimationProfile? = nil,
        upperRowHeight: CGFloat? = nil,
        lowerRowHeight: CGFloat? = nil,
        dividerHeight: CGFloat = 1
    ) -> PeriodConveyorStripSpec? {
        let frames = cellFrames(template: template, containerSize: containerSize, dividerWidth: dividerHeight)
        guard !frames.isEmpty else {
            return nil
        }
        let baseProfile = animationProfile ?? .baseline(velocityY: velocityY)
        if template == .grid2x1,
           let upperRect = frames[.upper],
           let lowerRect = frames[.lower] {
            let resolvedUpper = (upperRowHeight.map { $0.isFinite && $0 > 0 } == true) ? upperRowHeight! : upperRect.height
            let resolvedLower = (lowerRowHeight.map { $0.isFinite && $0 > 0 } == true) ? lowerRowHeight! : lowerRect.height
            return PeriodSwipeTransitionLayout.makeStripSpec(
                paneMode: .dual,
                swipe: swipe,
                upperHeight: resolvedUpper,
                lowerHeight: resolvedLower,
                dividerHeight: dividerHeight,
                reduceMotion: reduceMotion,
                velocityY: velocityY,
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
            velocityY: velocityY,
            animationProfile: pacedProfile
        )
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
