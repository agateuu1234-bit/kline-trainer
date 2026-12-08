#if canImport(UIKit)
import CoreGraphics

extension ChartContainerView.Coordinator {

    func handleLegendTap(at point: CGPoint, in view: KLineView?) -> Bool {
        guard let view, let legend = view.renderState.indicatorLegend else {
            return false
        }
        if view.showsFusedTopBar, legend.topBarRect.contains(point) {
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
