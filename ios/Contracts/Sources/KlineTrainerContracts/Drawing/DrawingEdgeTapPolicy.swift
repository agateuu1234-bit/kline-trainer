// ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingEdgeTapPolicy.swift
// 顶部边缘画线/选中触摸容差与跨区点击桥接纯策略（无 UIKit 依赖，host swift test 全覆盖）。

import CoreGraphics

enum DrawingEdgeTapPolicy {
    /// 主图顶边上方容差带高度（pt）：覆盖落在顶栏底缘或上面板 MACD 最底缘的偏高点击。
    static let topEdgeSlop: CGFloat = 12

    /// 若上图底部 `topEdgeSlop` 区域被点击且不在主图范围内（仅竖向双屏），转发为下图主图顶边（`y = 0`）的坐标。
    static func forwardedLowerPanelTopPoint(
        from panel: PanelId,
        point: CGPoint,
        bounds: CGRect,
        mainChartFrame: CGRect,
        dualAxis: DualPaneLayoutAxis = .vertical
    ) -> CGPoint? {
        guard dualAxis == .vertical,
              panel == .upper,
              bounds.width > 0, bounds.height > 0,
              (bounds.minX..<bounds.maxX).contains(point.x),
              (bounds.maxY - topEdgeSlop...bounds.maxY).contains(point.y),
              !mainChartFrame.contains(point)
        else { return nil }
        return CGPoint(x: point.x - bounds.minX, y: 0)
    }

    /// 顶栏底缘 `topEdgeSlop` 区域点击映射到目标面板主图顶边（`y = 0`）的目标面板与局部坐标。
    static func forwardedTopBarTapTarget(
        fromTopBarLocation location: CGPoint,
        barWidth: CGFloat,
        dualAxis: DualPaneLayoutAxis = .vertical,
        dividerThickness: CGFloat = 1
    ) -> (panel: PanelId, point: CGPoint)? {
        guard barWidth.isFinite, barWidth > 0,
              location.x.isFinite, location.y.isFinite,
              location.x >= 0, location.x < barWidth
        else { return nil }

        switch dualAxis {
        case .vertical:
            return (.upper, CGPoint(x: location.x, y: 0))
        case .horizontal:
            let safeDivider = (dividerThickness.isFinite && dividerThickness >= 0) ? dividerThickness : 0
            guard barWidth > safeDivider else { return nil }
            let panelWidth = (barWidth - safeDivider) * 0.5
            let rightStart = panelWidth + safeDivider
            if location.x < panelWidth {
                return (.upper, CGPoint(x: location.x, y: 0))
            }
            if location.x >= rightStart {
                return (.lower, CGPoint(x: location.x - rightStart, y: 0))
            }
            return nil
        }
    }
}

/// 顶栏 / 相邻面板顶边容差区点击 → 目标面板 `handleDrawingTap` 的只读转发桥。
@MainActor
final class ChartDrawingTapBridge {
    private var handlers: [PanelId: (ownerID: ObjectIdentifier?, handler: (CGPoint) -> Void)] = [:]

    func register(panel: PanelId, owner: AnyObject? = nil, handler: @escaping (CGPoint) -> Void) {
        handlers[panel] = (owner.map(ObjectIdentifier.init), handler)
    }

    func unregister(panel: PanelId, owner: AnyObject? = nil) {
        guard let owner else {
            handlers.removeValue(forKey: panel)
            return
        }
        if handlers[panel]?.ownerID == ObjectIdentifier(owner) {
            handlers.removeValue(forKey: panel)
        }
    }

    func forwardTap(to panel: PanelId, point: CGPoint) {
        handlers[panel]?.handler(point)
    }
}
