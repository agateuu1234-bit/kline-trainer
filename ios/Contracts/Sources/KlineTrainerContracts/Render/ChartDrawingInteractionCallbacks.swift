#if canImport(UIKit)
import CoreGraphics

struct ChartDrawingInteractionCallbacks {
    var onDrawingTouchPoint: ((PanelId, CGPoint, CGSize) -> Void)?
    var onRequestPeriodSwitch: ((PeriodDirection, SwipeDirection?, CGFloat) -> Bool)?

    init(
        onDrawingTouchPoint: ((PanelId, CGPoint, CGSize) -> Void)? = nil,
        onRequestPeriodSwitch: ((PeriodDirection, SwipeDirection?, CGFloat) -> Bool)? = nil
    ) {
        self.onDrawingTouchPoint = onDrawingTouchPoint
        self.onRequestPeriodSwitch = onRequestPeriodSwitch
    }
}
#endif
