// ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingEdgeTapPolicy.swift
// 顶部边缘画线/选中触摸容差与跨区点击桥接纯策略（无 UIKit 依赖，host swift test 全覆盖）。

import CoreGraphics

enum DrawingEdgeTapPolicy {
    /// 主图顶边上方容差带高度（pt）：覆盖落在顶栏底缘或上面板 MACD 最底缘的偏高点击。
    static let topEdgeSlop: CGFloat = 12

    /// 若上图底部 `topEdgeSlop` 区域被点击且不在主图范围内，转发为下图主图顶边（`y = 0`）的坐标。
    static func forwardedLowerPanelTopPoint(
        from panel: PanelId,
        point: CGPoint,
        bounds: CGRect,
        mainChartFrame: CGRect
    ) -> CGPoint? {
        guard panel == .upper,
              bounds.width > 0, bounds.height > 0,
              (bounds.minX..<bounds.maxX).contains(point.x),
              (bounds.maxY - topEdgeSlop...bounds.maxY).contains(point.y),
              !mainChartFrame.contains(point)
        else { return nil }
        return CGPoint(x: point.x - bounds.minX, y: 0)
    }

    /// 顶栏底缘 `topEdgeSlop` 区域点击映射到上图主图顶边（`y = 0`）的坐标。
    static func forwardedUpperPanelTopPoint(fromTopBarLocation location: CGPoint, barWidth: CGFloat) -> CGPoint? {
        guard barWidth > 0,
              location.x.isFinite, location.y.isFinite,
              location.x >= 0, location.x < barWidth
        else { return nil }
        return CGPoint(x: location.x, y: 0)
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
