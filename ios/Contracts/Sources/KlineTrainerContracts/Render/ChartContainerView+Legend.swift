#if canImport(UIKit)
import CoreGraphics

extension ChartContainerView.Coordinator {

    func handleLegendTap(at point: CGPoint, in view: KLineView?) -> Bool {
        guard let view,
              let legend = view.renderState.indicatorLegend,
              legend.mainSafeBandHeight >= 14,
              isMainLegendExpanded || legend.hasMainOverflow,
              legend.mainHitRect.contains(point) else {
            return false
        }
        isMainLegendExpanded.toggle()
        rebuildRenderState(bounds: view.bounds)
        return true
    }

    func syncMainLegendExpansion(for legend: IndicatorLegendData?) {
        if legend?.hasMainOverflow != true {
            isMainLegendExpanded = false
        }
    }
}
#endif
