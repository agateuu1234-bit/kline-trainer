#if canImport(UIKit)
import CoreGraphics

extension ChartContainerView.Coordinator {

    private func isPointShieldedInDrawingMode(_ point: CGPoint) -> Bool {
        guard let engine, engine.drawingSession.drawingModeActive else {
            return false
        }
        return !DrawingEditRouter.passesPanelShields(
            session: engine.drawingSession,
            panel: panel,
            point: point
        )
    }

    func handleLegendTap(at point: CGPoint, in view: KLineView?) -> Bool {
        guard let view, let legend = view.renderState.indicatorLegend else {
            return false
        }
        guard !isPointShieldedInDrawingMode(point) else {
            return false
        }
        if !view.paneDisplayMode.isMultiGrid,
           (view.showsFusedTopBar || view.paneDisplayMode != .dual),
           onTogglePane != nil,
           legend.topBarRect.contains(point) {
            onTogglePane?()
            return true
        }
        return false
    }

    func handleLegendPan(at point: CGPoint, deltaX: CGFloat, phase: GesturePhase, in view: KLineView?) -> Bool {
        guard let view, let legend = view.renderState.indicatorLegend else {
            return false
        }
        switch phase {
        case .began:
            guard !isPointShieldedInDrawingMode(point) else {
                return false
            }
            return IndicatorLegendLayout.shouldBeginHorizontalLegendPan(at: point, legend: legend)
        case .changed, .ended, .cancelled:
            guard IndicatorLegendLayout.maxHorizontalScrollOffset(for: legend) > 0 else {
                return false
            }
            if deltaX != 0 {
                view.scrollHorizontalLegend(by: -deltaX)
            }
            return true
        }
    }
}
#endif
