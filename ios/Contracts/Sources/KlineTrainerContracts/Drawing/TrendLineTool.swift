// ios/Contracts/Sources/KlineTrainerContracts/Drawing/TrendLineTool.swift
// Spec: docs/superpowers/specs/2026-11-27-drawing-tools-P1c-4-trendline-design.md (D146)
// 2 锚趋势线（直线 / 射线 / 线段）：Liang-Barsky 统一裁剪；render / hitTest / isVisible 同源（D131）。
// 跨平台：仅 CoreGraphics（与 DrawingTool protocol 一致，无 UIKit）。

import CoreGraphics

@MainActor
public struct TrendLineTool: DrawingTool {
    public static var type: DrawingToolType { .trend }
    public var requiredAnchors: ClosedRange<Int> { 2...2 }

    public init() {}

    /// 命中容差（点），与水平线保持一致。
    private static let hitTolerance: CGFloat = 8

    /// Liang-Barsky 裁剪两点连线至主图视口；两锚重合、非有限坐标、空框或完全不可见/切角一律返回 nil。
    nonisolated static func clipSegmentPoints(
        p1: CGPoint,
        p2: CGPoint,
        subType: LineSubType,
        frame: CGRect
    ) -> (start: CGPoint, end: CGPoint)? {
        guard p1.x.isFinite, p1.y.isFinite, p2.x.isFinite, p2.y.isFinite else { return nil }
        guard frame.width > 0, frame.height > 0 else { return nil }
        let dx = p2.x - p1.x
        let dy = p2.y - p1.y
        guard dx != 0 || dy != 0 else { return nil }

        var t0: CGFloat
        var t1: CGFloat
        switch subType {
        case .segment:
            t0 = 0
            t1 = 1
        case .ray:
            t0 = 0
            t1 = .infinity
        case .straight:
            t0 = -.infinity
            t1 = .infinity
        }

        let edges: [(p: CGFloat, q: CGFloat)] = [
            (-dx, p1.x - frame.minX),
            (dx, frame.maxX - p1.x),
            (-dy, p1.y - frame.minY),
            (dy, frame.maxY - p1.y),
        ]
        for (p, q) in edges {
            if p == 0 {
                if q < 0 { return nil }
            } else {
                let r = q / p
                if p < 0 {
                    if r > t1 { return nil }
                    if r > t0 { t0 = r }
                } else {
                    if r < t0 { return nil }
                    if r < t1 { t1 = r }
                }
            }
        }

        guard t0 < t1, t0.isFinite, t1.isFinite else { return nil }
        return (
            start: CGPoint(x: p1.x + t0 * dx, y: p1.y + t0 * dy),
            end: CGPoint(x: p1.x + t1 * dx, y: p1.y + t1 * dy)
        )
    }

    /// 统一可见线段纯函数（render / hitTest / isVisible 三者唯一共用，D131）。
    nonisolated static func visibleSegment(
        for drawing: DrawingObject,
        mapper: CoordinateMapper
    ) -> (start: CGPoint, end: CGPoint)? {
        guard drawing.anchors.count >= 2 else { return nil }
        let a0 = drawing.anchors[0]
        let a1 = drawing.anchors[1]
        let startIdx = mapper.viewport.startIndex
        guard !a0.candleIndex.subtractingReportingOverflow(startIdx).overflow,
              !a1.candleIndex.subtractingReportingOverflow(startIdx).overflow
        else { return nil }

        let p1 = CGPoint(x: mapper.indexToX(a0.candleIndex), y: mapper.priceToY(a0.price))
        let p2 = CGPoint(x: mapper.indexToX(a1.candleIndex), y: mapper.priceToY(a1.price))
        return clipSegmentPoints(
            p1: p1,
            p2: p2,
            subType: drawing.lineSubType,
            frame: mapper.viewport.mainChartFrame
        )
    }

    public func render(
        ctx: CGContext,
        mapper: CoordinateMapper,
        drawing: DrawingObject,
        scheme: AppColorScheme,
        isSelected: Bool
    ) {
        render(ctx: ctx, mapper: mapper, drawing: drawing, scheme: scheme, skin: .default, isSelected: isSelected)
    }

    public func render(
        ctx: CGContext,
        mapper: CoordinateMapper,
        drawing: DrawingObject,
        scheme: AppColorScheme,
        skin: AppChartSkin,
        isSelected: Bool
    ) {
        _ = isSelected
        guard let seg = Self.visibleSegment(for: drawing, mapper: mapper) else { return }
        ctx.saveGState()
        let rgba = DrawingColorResolver.resolve(drawing.colorToken, scheme: scheme, skin: skin)
        ctx.setStrokeColor(CGColor(
            srgbRed: CGFloat(rgba.red),
            green: CGFloat(rgba.green),
            blue: CGFloat(rgba.blue),
            alpha: CGFloat(rgba.alpha)
        ))
        ctx.setLineWidth(HorizontalLineTool.lineWidth(forThickness: drawing.thickness))
        let dash = HorizontalLineTool.dashPattern(for: drawing.lineStyle)
        if dash.isEmpty {
            ctx.setLineDash(phase: 0, lengths: [])
        } else {
            ctx.setLineDash(phase: 0, lengths: dash)
        }
        ctx.move(to: seg.start)
        ctx.addLine(to: seg.end)
        ctx.strokePath()
        ctx.restoreGState()
    }

    public func hitTest(point: CGPoint, mapper: CoordinateMapper, drawing: DrawingObject) -> Bool {
        guard let seg = Self.visibleSegment(for: drawing, mapper: mapper) else { return false }
        return Self.distanceFromPoint(point, toSegmentStart: seg.start, end: seg.end) <= Self.hitTolerance
    }

    public func isVisible(drawing: DrawingObject, mapper: CoordinateMapper) -> Bool {
        Self.visibleSegment(for: drawing, mapper: mapper) != nil
    }

    nonisolated static func distanceFromPoint(
        _ p: CGPoint,
        toSegmentStart a: CGPoint,
        end b: CGPoint
    ) -> CGFloat {
        let abx = b.x - a.x
        let aby = b.y - a.y
        let lenSq = abx * abx + aby * aby
        guard lenSq > 0 else { return hypot(p.x - a.x, p.y - a.y) }
        let rawT = ((p.x - a.x) * abx + (p.y - a.y) * aby) / lenSq
        let t = min(max(rawT, 0), 1)
        let projX = a.x + t * abx
        let projY = a.y + t * aby
        return hypot(p.x - projX, p.y - projY)
    }
}
