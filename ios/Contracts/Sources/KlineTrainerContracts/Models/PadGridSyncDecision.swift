import CoreGraphics
import Foundation

/// Host-testable decision gate controlling whether `TrainingView` commits a resolved layout.
public enum PadGridSyncDecision {
    public static func shouldApplyResolvedLayout(
        resolved: ResolvedPadGridLayout,
        currentPaneMode: PaneDisplayMode,
        lastSyncKey: PadGridLayoutSyncKey?,
        currentSyncKey: PadGridLayoutSyncKey,
        isExplicitTrigger: Bool,
        config: MultiGridLayoutConfig? = nil,
        isTemporarilyZoomedFromMultiGrid: Bool = false
    ) -> Bool {
        if isExplicitTrigger {
            return true
        }
        if isTemporarilyZoomedFromMultiGrid {
            return lastSyncKey != currentSyncKey
        }
        if let disabledOutcome = shouldApplyWhenTemplateDisabled(
            config: config,
            currentPaneMode: currentPaneMode,
            lastSyncKey: lastSyncKey,
            currentSyncKey: currentSyncKey
        ) {
            return disabledOutcome
        }
        return lastSyncKey != currentSyncKey
            || (resolved.usesMultiGrid && currentPaneMode != resolved.effectivePaneMode)
    }

    private static func shouldApplyWhenTemplateDisabled(
        config: MultiGridLayoutConfig?,
        currentPaneMode: PaneDisplayMode,
        lastSyncKey: PadGridLayoutSyncKey?,
        currentSyncKey: PadGridLayoutSyncKey
    ) -> Bool? {
        guard let config,
              config.template(for: currentSyncKey.orientation) == nil,
              !currentPaneMode.isMultiGrid else {
            return nil
        }
        guard let previousKey = lastSyncKey else {
            return false
        }
        if previousKey.orientation != currentSyncKey.orientation {
            return config.template(for: previousKey.orientation) != nil
        }
        return previousKey.desiredTemplate != currentSyncKey.desiredTemplate
    }

    public static func isExplicitSingleCell(
        deviceFamily: AppDeviceFamily,
        containerSize: CGSize,
        config: MultiGridLayoutConfig
    ) -> Bool {
        guard deviceFamily == .padOrDesktop,
              containerSize.width > 0,
              containerSize.height > 0 else {
            return false
        }
        let orientation = MultiGridLayoutResolver.orientation(for: containerSize)
        return config.template(for: orientation) == .grid1x1
    }
}
