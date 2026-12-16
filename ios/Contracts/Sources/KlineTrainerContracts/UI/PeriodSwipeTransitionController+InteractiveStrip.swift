#if canImport(UIKit)
import CoreGraphics
import UIKit

extension PeriodSwipeTransitionController {

    func mountInteractiveStepStrip(
        swipe: SwipeDirection,
        paneMode: PaneDisplayMode,
        current: [PanelId: PanelSnapshot],
        target: [PanelId: PanelSnapshot],
        profile: PeriodSwipeAnimationProfile,
        outSlideDeltaY: inout CGFloat
    ) -> Bool {
        if paneMode == .dual, dualPaneAxis == .horizontal {
            return mountHorizontalDualInteractiveStepStrip(
                swipe: swipe,
                current: current,
                target: target,
                profile: profile,
                outSlideDeltaY: &outSlideDeltaY
            )
        }
        switch paneMode {
        case .dual, .multiGrid(.grid2x1):
            return mountDualInteractiveStepStrip(
                paneMode: paneMode,
                swipe: swipe,
                current: current,
                target: target,
                profile: profile,
                outSlideDeltaY: &outSlideDeltaY
            )
        case .single(let visible):
            return mountSingleInteractiveStepStrip(
                visible: visible,
                swipe: swipe,
                current: current,
                target: target,
                profile: profile,
                outSlideDeltaY: &outSlideDeltaY
            )
        case .multiGrid(let template):
            return mountMultiGridInteractiveStepStrip(
                template: template,
                swipe: swipe,
                current: current,
                target: target,
                profile: profile,
                outSlideDeltaY: &outSlideDeltaY
            )
        }
    }

    private func mountHorizontalDualInteractiveStepStrip(
        swipe: SwipeDirection,
        current: [PanelId: PanelSnapshot],
        target: [PanelId: PanelSnapshot],
        profile: PeriodSwipeAnimationProfile,
        outSlideDeltaY: inout CGFloat
    ) -> Bool {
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

    private func mountDualInteractiveStepStrip(
        paneMode: PaneDisplayMode,
        swipe: SwipeDirection,
        current: [PanelId: PanelSnapshot],
        target: [PanelId: PanelSnapshot],
        profile: PeriodSwipeAnimationProfile,
        outSlideDeltaY: inout CGFloat
    ) -> Bool {
        guard let oldUpper = current[.upper],
              let oldLower = current[.lower],
              let newUpper = target[.upper],
              let newLower = target[.lower] else {
            return false
        }
        let dividerHeight = resolvedDividerHeight(
            paneMode: paneMode,
            upperHeight: oldUpper.size.height,
            lowerHeight: oldLower.size.height
        )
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
    }

    private func mountSingleInteractiveStepStrip(
        visible: PanelId,
        swipe: SwipeDirection,
        current: [PanelId: PanelSnapshot],
        target: [PanelId: PanelSnapshot],
        profile: PeriodSwipeAnimationProfile,
        outSlideDeltaY: inout CGFloat
    ) -> Bool {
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
    }

    func mountInteractiveBoundaryStrip(
        swipe: SwipeDirection,
        paneMode: PaneDisplayMode,
        current: [PanelId: PanelSnapshot],
        profile: PeriodSwipeAnimationProfile
    ) -> Bool {
        if paneMode == .dual, dualPaneAxis == .horizontal {
            return mountHorizontalDualInteractiveBoundaryStrip(
                swipe: swipe,
                current: current,
                profile: profile
            )
        }
        guard let payload = captureInteractiveBoundaryPayload(paneMode: paneMode, current: current) else {
            return false
        }
        let dividerH = resolvedDividerHeight(
            paneMode: paneMode,
            upperHeight: payload.upperHeight,
            lowerHeight: payload.lowerHeight
        )
        guard let spec = PeriodSwipeTransitionLayout.makeBoundaryBounceSpec(
            paneMode: paneMode,
            swipe: swipe,
            upperHeight: payload.upperHeight,
            lowerHeight: payload.lowerHeight,
            dividerHeight: dividerH,
            reduceMotion: false,
            animationProfile: profile
        ) else {
            return false
        }
        activeBoundaryBounceSpec = spec
        return hostView?.mountInteractiveBoundaryBackdrop(spec: spec, images: payload.images) ?? false
    }

    private func mountHorizontalDualInteractiveBoundaryStrip(
        swipe: SwipeDirection,
        current: [PanelId: PanelSnapshot],
        profile: PeriodSwipeAnimationProfile
    ) -> Bool {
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

    private func captureInteractiveBoundaryPayload(
        paneMode: PaneDisplayMode,
        current: [PanelId: PanelSnapshot]
    ) -> VerticalConveyorPayload? {
        switch paneMode {
        case .dual:
            guard let u = current[.upper], let l = current[.lower] else { return nil }
            return VerticalConveyorPayload(
                images: [.currentUpper: u.image, .currentLower: l.image],
                upperHeight: u.size.height,
                lowerHeight: l.size.height
            )
        case .single(let visible):
            guard let s = current[visible] else { return nil }
            return VerticalConveyorPayload(
                images: [.currentSingle: s.image],
                upperHeight: (visible == .lower) ? 0 : s.size.height,
                lowerHeight: (visible == .lower) ? s.size.height : 0
            )
        case .multiGrid(let template):
            guard let gridSnap = composeMultiGridSnapshot(template: template, snapshots: current) else {
                return nil
            }
            return VerticalConveyorPayload(
                images: [.currentSingle: gridSnap.image],
                upperHeight: gridSnap.size.height,
                lowerHeight: 0
            )
        }
    }
}
#endif
