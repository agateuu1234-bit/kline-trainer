#if canImport(UIKit)
import CoreGraphics
import Foundation

extension DrawingLoupeHostView.Coordinator {
    func applyConfiguration(
        handedness: LandscapeHandedness,
        zoomedPanelFrame: CGRect?,
        singlePanePeriodBarHeight: CGFloat
    ) {
        self.handedness = handedness
        self.zoomedPanelFrame = zoomedPanelFrame
        self.singlePanePeriodBarHeight = singlePanePeriodBarHeight
    }

    func resolvedCandidateSingleFrame(for visiblePanel: PanelId) -> CGRect? {
        switch visiblePanel {
        case .upper: return upperFrame
        case .lower: return lowerFrame
        default: return zoomedPanelFrame
        }
    }

    func resolvedMultiGridLoupeFrame(
        template: MultiGridTemplate,
        state: DrawingLoupeState,
        containerBounds: CGRect
    ) -> CGRect? {
        let request = DrawingLoupeLayout.MultiGridLoupeRequest(
            template: template,
            sourcePanel: state.sourcePanel,
            containerBounds: containerBounds,
            containerOrientation: nil,
            handedness: handedness,
            fingerPointInPanel: state.focalPointInPanel,
            previousCorner: previousSinglePaneCorner,
            topSafeInset: state.topSafeInset,
            horizontalLeadingInset: horizontalLeadingInset,
            horizontalTrailingInset: horizontalTrailingInset
        )
        guard let resolved = DrawingLoupeLayout.multiGridLoupeResolution(request) else {
            previousSinglePaneCorner = nil
            return nil
        }
        previousSinglePaneCorner = resolved.corner
        return resolved.frame
    }
}
#endif
