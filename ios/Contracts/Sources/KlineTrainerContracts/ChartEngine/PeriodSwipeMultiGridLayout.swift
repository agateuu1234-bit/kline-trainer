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

    public static func makeMultiGridStripSpec(
        template: MultiGridTemplate,
        swipe: SwipeDirection,
        containerSize: CGSize,
        reduceMotion: Bool,
        velocityY: CGFloat = 0,
        animationProfile: PeriodSwipeAnimationProfile? = nil
    ) -> PeriodConveyorStripSpec? {
        guard !cellFrames(template: template, containerSize: containerSize).isEmpty else {
            return nil
        }
        return PeriodSwipeTransitionLayout.makeStripSpec(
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
