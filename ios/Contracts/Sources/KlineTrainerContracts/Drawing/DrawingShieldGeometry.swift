import CoreGraphics
import Foundation

enum DrawingShieldResolution: Equatable, Sendable {
    case clearAll
    case pendingAll
    case resolved(upper: DrawingSession.PanelShield, lower: DrawingSession.PanelShield)
}

enum DrawingTextInputShieldResolution: Equatable, Sendable {
    case clearAll
    case hold
    case resolved(upper: CGRect?, lower: CGRect?)
}

enum DrawingShieldGeometry {

    static func resolveStyleShields(
        paneMode: PaneDisplayMode,
        stylePanelVisible: Bool,
        overlayFrame: CGRect?,
        upperFrame: CGRect?,
        lowerFrame: CGRect?
    ) -> DrawingShieldResolution {
        guard stylePanelVisible else { return .clearAll }
        guard let overlayFrame else { return .pendingAll }

        switch paneMode {
        case .dual:
            guard let upperFrame, let lowerFrame else { return .pendingAll }
            return .resolved(
                upper: panelShield(overlay: overlayFrame, panelFrame: upperFrame),
                lower: panelShield(overlay: overlayFrame, panelFrame: lowerFrame)
            )
        case .single(.upper):
            guard let upperFrame else { return .pendingAll }
            return .resolved(
                upper: panelShield(overlay: overlayFrame, panelFrame: upperFrame),
                lower: .unshielded
            )
        case .single(.lower):
            guard let lowerFrame else { return .pendingAll }
            return .resolved(
                upper: .unshielded,
                lower: panelShield(overlay: overlayFrame, panelFrame: lowerFrame)
            )
        }
    }

    static func resolveTextInputShields(
        paneMode: PaneDisplayMode,
        showsTextInputBar: Bool,
        overlayFrame: CGRect?,
        upperFrame: CGRect?,
        lowerFrame: CGRect?
    ) -> DrawingTextInputShieldResolution {
        guard showsTextInputBar else { return .clearAll }
        guard let overlayFrame else { return .hold }

        switch paneMode {
        case .dual:
            guard let upperFrame, let lowerFrame else { return .hold }
            return .resolved(
                upper: localIntersection(overlay: overlayFrame, panelFrame: upperFrame),
                lower: localIntersection(overlay: overlayFrame, panelFrame: lowerFrame)
            )
        case .single(.upper):
            guard let upperFrame else { return .hold }
            return .resolved(
                upper: localIntersection(overlay: overlayFrame, panelFrame: upperFrame),
                lower: nil
            )
        case .single(.lower):
            guard let lowerFrame else { return .hold }
            return .resolved(
                upper: nil,
                lower: localIntersection(overlay: overlayFrame, panelFrame: lowerFrame)
            )
        }
    }

    private static func panelShield(overlay: CGRect, panelFrame: CGRect) -> DrawingSession.PanelShield {
        guard let localRect = localIntersection(overlay: overlay, panelFrame: panelFrame) else {
            return .unshielded
        }
        return .rect(localRect)
    }

    private static func localIntersection(overlay: CGRect, panelFrame: CGRect) -> CGRect? {
        let hit = overlay.intersection(panelFrame)
        guard !hit.isNull, !hit.isEmpty else { return nil }
        return hit.offsetBy(dx: -panelFrame.minX, dy: -panelFrame.minY)
    }
}
