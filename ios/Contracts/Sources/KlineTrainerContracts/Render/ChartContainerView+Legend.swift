#if canImport(UIKit)
import CoreGraphics

extension ChartContainerView.Coordinator {

    func handleLegendTap(at point: CGPoint, in view: KLineView?) -> Bool {
        guard let view, let legend = view.renderState.indicatorLegend else {
            return false
        }
        if view.showsFusedTopBar {
            return handleFusedTopBarOrLegendTap(at: point, legend: legend, in: view)
        }
        guard legend.mainSafeBandHeight >= 14,
              isMainLegendExpanded || legend.hasMainOverflow,
              legend.mainHitRect.contains(point) else {
            return false
        }
        isMainLegendExpanded.toggle()
        if !isMainLegendExpanded {
            view.expandedLegendScrollOffset = 0
        }
        rebuildRenderState(bounds: view.bounds)
        return true
    }

    private func handleFusedTopBarOrLegendTap(
        at point: CGPoint,
        legend: IndicatorLegendData,
        in view: KLineView
    ) -> Bool {
        if isMainLegendExpanded {
            if legend.toggleIconRect.contains(point) {
                isMainLegendExpanded = false
                view.expandedLegendScrollOffset = 0
                rebuildRenderState(bounds: view.bounds)
                onTogglePane?()
                return true
            }
            if legend.mainHitRect.contains(point) {
                isMainLegendExpanded = false
                view.expandedLegendScrollOffset = 0
                rebuildRenderState(bounds: view.bounds)
                return true
            }
            return false
        }
        if legend.hasMainOverflow,
           let badgeRect = legend.overflowBadgeRect,
           badgeRect.insetBy(dx: -4, dy: -4).contains(point) {
            isMainLegendExpanded = true
            rebuildRenderState(bounds: view.bounds)
            return true
        }
        if legend.topBarRect.contains(point) {
            onTogglePane?()
            return true
        }
        return false
    }

    func handleLegendPan(at point: CGPoint, deltaY: CGFloat, phase: GesturePhase, in view: KLineView?) -> Bool {
        guard let view,
              let legend = view.renderState.indicatorLegend,
              legend.isMainExpanded,
              IndicatorLegendLayout.maxExpandedScrollOffset(for: legend) > 0 else {
            return false
        }
        switch phase {
        case .began:
            guard legend.mainHitRect.contains(point) else { return false }
            if deltaY != 0 {
                view.scrollExpandedLegend(by: -deltaY)
            }
            return true
        case .changed, .ended, .cancelled:
            if deltaY != 0 {
                view.scrollExpandedLegend(by: -deltaY)
            }
            return true
        }
    }

    func syncMainLegendExpansion(for legend: IndicatorLegendData?, in view: KLineView? = nil) {
        if legend?.hasMainOverflow != true {
            isMainLegendExpanded = false
            view?.expandedLegendScrollOffset = 0
        }
    }
}
#endif
