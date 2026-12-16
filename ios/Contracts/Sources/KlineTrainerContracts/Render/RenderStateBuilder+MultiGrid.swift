import CoreGraphics
import Foundation

extension RenderStateBuilder {

    @MainActor
    static func resolveSubChartCapacityLimit(
        engine: TrainingEngine,
        bounds: CGRect,
        options: RenderBuildOptions
    ) -> Int {
        if let explicit = options.maxVisibleSubCharts {
            return explicit
        }
        let defaultFormFactor: SubChartCapacityPolicy.ScreenFormFactor =
            (engine.paneMode.isMultiGrid || engine.isTemporarilyZoomedFromMultiGrid)
            ? .largeTabletOrDesktop
            : .compactPhone
        let inferredFormFactor = options.formFactorOverride ?? defaultFormFactor
        let usesPadCapacity = engine.paneMode.isMultiGrid
            || engine.isTemporarilyZoomedFromMultiGrid
            || inferredFormFactor == .largeTabletOrDesktop
        let resolvedOrientation = options.orientationOverride
            ?? SubChartCapacityPolicy.orientation(boundsSize: bounds.size)
        return SubChartCapacityPolicy.maxVisibleSubCharts(
            paneMode: engine.paneMode,
            orientation: resolvedOrientation,
            formFactor: inferredFormFactor,
            panelHeight: usesPadCapacity ? bounds.height : nil,
            customConfig: usesPadCapacity ? engine.padSubChartCapacityConfig : .default
        )
    }

    @MainActor
    static func resolvedDrawingSlotPeriod(
        engine: TrainingEngine,
        panel: PanelId,
        resolvedUpper: Period,
        resolvedLower: Period,
        slotOverrides: [PanelId: Period]?
    ) -> Period {
        if let explicitOverride = slotOverrides?[panel] {
            return explicitOverride
        }
        if panel == .upper { return resolvedUpper }
        if panel == .lower { return resolvedLower }
        return engine.panelState(for: panel).period
    }

    @MainActor
    static func otherVisibleSlotPeriods(
        engine: TrainingEngine,
        excluding panel: PanelId,
        resolvedUpper: Period,
        resolvedLower: Period,
        slotOverrides: [PanelId: Period]?
    ) -> Set<Period> {
        Set(
            engine.paneMode.visiblePanels
                .filter { $0 != panel }
                .map { slot in
                    resolvedDrawingSlotPeriod(
                        engine: engine,
                        panel: slot,
                        resolvedUpper: resolvedUpper,
                        resolvedLower: resolvedLower,
                        slotOverrides: slotOverrides
                    )
                }
        )
    }

    static func multiGridDrawingBelongsToPanel(
        _ drawing: DrawingObject,
        panel: PanelId,
        targetPanelPeriod: Period,
        otherVisiblePeriods: Set<Period>
    ) -> Bool {
        guard drawing.period == targetPanelPeriod else { return false }
        if otherVisiblePeriods.contains(targetPanelPeriod) {
            return drawing.panelPosition == panel.slotIndex
        }
        return true
    }
}
