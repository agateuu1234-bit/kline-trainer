#if canImport(UIKit)
import CoreGraphics
import UIKit

extension PeriodSwipeTransitionController {

    struct VerticalConveyorPayload {
        let images: [PeriodConveyorSlotRole: UIImage]
        let upperHeight: CGFloat
        let lowerHeight: CGFloat
    }

    func buildMultiGridStripSpec(
        template: MultiGridTemplate,
        swipe: SwipeDirection,
        payload: VerticalConveyorPayload,
        dividerHeight: CGFloat,
        velocityY: CGFloat,
        profile: PeriodSwipeAnimationProfile
    ) -> PeriodConveyorStripSpec? {
        let containerSize = resolvedMultiGridStripSize(
            template: template,
            payload: payload,
            dividerHeight: dividerHeight
        )
        let dualMetrics: MultiGridDualRowMetrics? = (template == .grid2x1)
            ? MultiGridDualRowMetrics(
                upperHeight: payload.upperHeight,
                lowerHeight: payload.lowerHeight,
                dividerHeight: dividerHeight
            )
            : nil
        return PeriodSwipeMultiGridLayout.makeMultiGridStripSpec(
            template: template,
            swipe: swipe,
            containerSize: containerSize,
            reduceMotion: false,
            motion: MultiGridStripMotion(velocityY: velocityY, animationProfile: profile),
            dualRowMetrics: dualMetrics
        )
    }

    private func resolvedMultiGridStripSize(
        template: MultiGridTemplate,
        payload: VerticalConveyorPayload,
        dividerHeight: CGFloat
    ) -> CGSize {
        if let hostView, hostView.bounds.width > 0, hostView.bounds.height > 0 {
            return hostView.bounds.size
        }
        let maxWidth = payload.images.values.map(\.size.width).max() ?? 1
        let height = (template == .grid2x1)
            ? (payload.upperHeight + dividerHeight + payload.lowerHeight)
            : payload.upperHeight
        return CGSize(width: max(1, maxWidth), height: height)
    }

    func resolvedMultiGridSettlementProfile(
        baseProfile: PeriodSwipeAnimationProfile,
        paneMode: PaneDisplayMode,
        hasTarget: Bool,
        shouldCommit: Bool,
        containerHeight: CGFloat
    ) -> PeriodSwipeAnimationProfile {
        guard case .multiGrid(let template) = paneMode,
              template != .grid2x1,
              hasTarget,
              shouldCommit else {
            return baseProfile
        }
        return PeriodSwipeMultiGridLayout.pacedAnimationProfile(
            baseProfile,
            travelDistance: containerHeight
        )
    }

    func captureMultiGridBoundaryPayload(
        template: MultiGridTemplate,
        from providers: [PanelId: OwnedSnapshotProvider]
    ) -> VerticalConveyorPayload? {
        guard let slotSnaps = collectMultiGridSnapshots(template: template, from: providers),
              let gridSnap = composeMultiGridSnapshot(template: template, snapshots: slotSnaps) else {
            return nil
        }
        return VerticalConveyorPayload(
            images: [.currentSingle: gridSnap.image],
            upperHeight: gridSnap.size.height,
            lowerHeight: 0
        )
    }

    func captureMultiGridPostSwitchPayload(
        template: MultiGridTemplate,
        exiting: PanelSnapshot
    ) -> VerticalConveyorPayload? {
        guard let slotSnaps = collectMultiGridSnapshots(template: template, from: postSwitchProviders),
              let entering = composeMultiGridSnapshot(template: template, snapshots: slotSnaps) else {
            return nil
        }
        return VerticalConveyorPayload(
            images: [.exitingSingle: exiting.image, .newSingle: entering.image],
            upperHeight: entering.size.height,
            lowerHeight: 0
        )
    }

    func mountMultiGridInteractiveStepStrip(
        template: MultiGridTemplate,
        swipe: SwipeDirection,
        current: [PanelId: PanelSnapshot],
        target: [PanelId: PanelSnapshot],
        profile: PeriodSwipeAnimationProfile,
        outSlideDeltaY: inout CGFloat
    ) -> Bool {
        guard let oldGrid = composeMultiGridSnapshot(template: template, snapshots: current),
              let newGrid = composeMultiGridSnapshot(template: template, snapshots: target),
              let spec = PeriodSwipeMultiGridLayout.makeMultiGridStripSpec(
                template: template,
                swipe: swipe,
                containerSize: oldGrid.size,
                reduceMotion: false,
                motion: MultiGridStripMotion(animationProfile: profile)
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

    func collectMultiGridSnapshots(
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

    func composeMultiGridSnapshot(
        template: MultiGridTemplate,
        snapshots: [PanelId: PanelSnapshot]
    ) -> PanelSnapshot? {
        let panels = template.panelIds
        guard panels.allSatisfy({ snapshots[$0] != nil }) else { return nil }
        let sampleImageScale = panels.lazy.compactMap { snapshots[$0]?.image.scale }.first ?? 2.0
        let scale = max(1.0, hostView?.traitCollection.displayScale ?? sampleImageScale)
        let dividerWidth: CGFloat = 1.0 / scale
        guard let containerSize = resolvedMultiGridContainerSize(
            template: template,
            snapshots: snapshots,
            dividerWidth: dividerWidth
        ) else {
            return nil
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

    private func resolvedMultiGridContainerSize(
        template: MultiGridTemplate,
        snapshots: [PanelId: PanelSnapshot],
        dividerWidth: CGFloat
    ) -> CGSize? {
        if let hostView,
           hostView.bounds.width.isFinite, hostView.bounds.height.isFinite,
           hostView.bounds.width > 0, hostView.bounds.height > 0 {
            return hostView.bounds.size
        }
        let sample = template.panelIds.lazy.compactMap { snapshots[$0]?.size }.first ?? .zero
        guard sample.width.isFinite, sample.height.isFinite,
              sample.width > 0, sample.height > 0 else {
            return nil
        }
        let totalHDivider = CGFloat(max(0, template.columns - 1)) * dividerWidth
        let totalVDivider = CGFloat(max(0, template.rows - 1)) * dividerWidth
        return CGSize(
            width: sample.width * CGFloat(template.columns) + totalHDivider,
            height: sample.height * CGFloat(template.rows) + totalVDivider
        )
    }
}
#endif
