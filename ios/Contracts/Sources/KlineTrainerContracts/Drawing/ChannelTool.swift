// ios/Contracts/Sources/KlineTrainerContracts/Drawing/ChannelTool.swift
// Spec: docs/superpowers/specs/2026-07-04-drawing-tools-expansion-design.md (§5.3, §3.1)
//       docs/superpowers/specs/2026-08-25-drawing-tools-P1c-split-addendum.md (§6, D108)
//       docs/superpowers/plans/2026-12-01-drawing-p1c-5-channel-rect.md
// 3 锚通道线（直线 / 射线 / 线段）：p1-p2 主线 + 过 p3 平行线 + 两线间半透明填充带；
// render / hitTest / isVisible 共用同一 visibleGeometry（D131）；跨平台仅 CoreGraphics。

import CoreGraphics

@MainActor
public struct ChannelTool: DrawingTool {
    public static var type: DrawingToolType { .channel }
    public var requiredAnchors: ClosedRange<Int> { 3...3 }

    public init() {}

    /// 命中容差（点），与水平线/趋势线保持一致。
    private static let hitTolerance: CGFloat = 8
    /// `.ray` 形态下过 p3 的平行线沿自身方向向后（正向射线即向左）延伸的固定长度（pt）。
    nonisolated private static let rayParallelBackExtension: CGFloat = 24
    /// 共线判据阈值（点），低于此值视为三点共线（保留线可见、跳过零面积填充）。
    nonisolated private static let collinearTolerance: CGFloat = 1e-6

    public struct VisibleGeometry: Equatable {
        public let mainLine: (start: CGPoint, end: CGPoint)?
        public let parallelLine: (start: CGPoint, end: CGPoint)?
        public let fillPolygon: [CGPoint]

        public static func == (lhs: VisibleGeometry, rhs: VisibleGeometry) -> Bool {
            let mainEqual = (lhs.mainLine == nil && rhs.mainLine == nil) ||
                (lhs.mainLine != nil && rhs.mainLine != nil &&
                 lhs.mainLine!.start == rhs.mainLine!.start &&
                 lhs.mainLine!.end == rhs.mainLine!.end)
            let parEqual = (lhs.parallelLine == nil && rhs.parallelLine == nil) ||
                (lhs.parallelLine != nil && rhs.parallelLine != nil &&
                 lhs.parallelLine!.start == rhs.parallelLine!.start &&
                 lhs.parallelLine!.end == rhs.parallelLine!.end)
            return mainEqual && parEqual && lhs.fillPolygon == rhs.fillPolygon
        }
    }

    /// Q6：通道线填充带昼夜不透明度（与线色同一 colorToken）。
    nonisolated static func fillOpacity(for scheme: AppColorScheme) -> CGFloat {
        scheme == .dark ? 0.24 : 0.10
    }

    /// 统一可见几何纯函数（render / hitTest / isVisible 三者唯一共用，D131）。
    nonisolated static func visibleGeometry(
        for drawing: DrawingObject,
        mapper: CoordinateMapper
    ) -> VisibleGeometry? {
        guard drawing.anchors.count >= 3 else { return nil }
        let a0 = drawing.anchors[0]
        let a1 = drawing.anchors[1]
        let a2 = drawing.anchors[2]
        let startIdx = mapper.viewport.startIndex
        guard !a0.candleIndex.subtractingReportingOverflow(startIdx).overflow,
              !a1.candleIndex.subtractingReportingOverflow(startIdx).overflow,
              !a2.candleIndex.subtractingReportingOverflow(startIdx).overflow
        else { return nil }

        let frame = mapper.viewport.mainChartFrame
        guard frame.width > 0, frame.height > 0 else { return nil }

        let p1 = CGPoint(x: mapper.indexToX(a0.candleIndex), y: mapper.priceToY(a0.price))
        let p2 = CGPoint(x: mapper.indexToX(a1.candleIndex), y: mapper.priceToY(a1.price))
        let p3 = CGPoint(x: mapper.indexToX(a2.candleIndex), y: mapper.priceToY(a2.price))
        guard p1.x.isFinite, p1.y.isFinite,
              p2.x.isFinite, p2.y.isFinite,
              p3.x.isFinite, p3.y.isFinite
        else { return nil }

        let dx = p2.x - p1.x
        let dy = p2.y - p1.y
        let lenSq = dx * dx + dy * dy
        guard lenSq > 0 else { return nil }
        let len = lenSq.squareRoot()
        let ux = dx / len
        let uy = dy / len

        // 非垂直主线按竖直平移（对齐 K 线跨度与 mockup）；垂直主线按水平平移。
        let shift: CGPoint
        if dx != 0 {
            let yOnMain = p1.y + ((p3.x - p1.x) / dx) * dy
            shift = CGPoint(x: 0, y: p3.y - yOnMain)
        } else {
            shift = CGPoint(x: p3.x - p1.x, y: 0)
        }
        let qBase = CGPoint(x: p1.x + shift.x, y: p1.y + shift.y)
        let qEndBase = CGPoint(x: p2.x + shift.x, y: p2.y + shift.y)
        let tP3 = ((p3.x - qBase.x) * dx + (p3.y - qBase.y) * dy) / lenSq

        let mainLine: (start: CGPoint, end: CGPoint)?
        let parallelLine: (start: CGPoint, end: CGPoint)?
        let rawQuad: [CGPoint]

        switch drawing.lineSubType {
        case .segment:
            let tMinP = min(0, tP3)
            let tMaxP = max(1, tP3)
            let qStart = CGPoint(x: qBase.x + tMinP * dx, y: qBase.y + tMinP * dy)
            let qEnd = CGPoint(x: qBase.x + tMaxP * dx, y: qBase.y + tMaxP * dy)
            mainLine = TrendLineTool.clipSegmentPoints(p1: p1, p2: p2, subType: .segment, frame: frame)
            parallelLine = TrendLineTool.clipSegmentPoints(p1: qStart, p2: qEnd, subType: .segment, frame: frame)
            rawQuad = [p1, p2, qEnd, qStart]

        case .ray:
            let qStart = CGPoint(
                x: p3.x - rayParallelBackExtension * ux,
                y: p3.y - rayParallelBackExtension * uy
            )
            let qNext = CGPoint(x: qStart.x + dx, y: qStart.y + dy)
            mainLine = TrendLineTool.clipSegmentPoints(p1: p1, p2: p2, subType: .ray, frame: frame)
            parallelLine = TrendLineTool.clipSegmentPoints(p1: qStart, p2: qNext, subType: .ray, frame: frame)
            let p1Proj = p1.x * ux + p1.y * uy
            let qStartProj = qStart.x * ux + qStart.y * uy
            let sFar = maxProjectionCoordinate(p1Proj: p1Proj, qStartProj: qStartProj, ux: ux, uy: uy, frame: frame)
            let mainFar = CGPoint(x: p1.x + (sFar - p1Proj) * ux, y: p1.y + (sFar - p1Proj) * uy)
            let parFar = CGPoint(x: qStart.x + (sFar - qStartProj) * ux, y: qStart.y + (sFar - qStartProj) * uy)
            rawQuad = [p1, mainFar, parFar, qStart]

        case .straight:
            mainLine = TrendLineTool.clipSegmentPoints(p1: p1, p2: p2, subType: .straight, frame: frame)
            parallelLine = TrendLineTool.clipSegmentPoints(p1: qBase, p2: qEndBase, subType: .straight, frame: frame)
            let midFrame = CGPoint(x: frame.midX, y: frame.midY)
            let centerProj = (midFrame.x - p1.x) * ux + (midFrame.y - p1.y) * uy
            let halfSpan = hypot(frame.width, frame.height) + hypot(shift.x, shift.y) + 100
            let sLow = centerProj - halfSpan
            let sHigh = centerProj + halfSpan
            let pLow = CGPoint(x: p1.x + sLow * ux, y: p1.y + sLow * uy)
            let pHigh = CGPoint(x: p1.x + sHigh * ux, y: p1.y + sHigh * uy)
            let qLow = CGPoint(x: pLow.x + shift.x, y: pLow.y + shift.y)
            let qHigh = CGPoint(x: pHigh.x + shift.x, y: pHigh.y + shift.y)
            rawQuad = [pLow, pHigh, qHigh, qLow]
        }

        let perpDist = abs((p3.x - p1.x) * dy - (p3.y - p1.y) * dx) / len
        let fillPolygon: [CGPoint]
        if perpDist < collinearTolerance {
            fillPolygon = []
        } else {
            let clipped = clipPolygon(rawQuad, to: frame)
            fillPolygon = (clipped.count >= 3 && Self.polygonArea(clipped) > 1e-3) ? clipped : []
        }

        guard mainLine != nil || parallelLine != nil || !fillPolygon.isEmpty else { return nil }
        return VisibleGeometry(mainLine: mainLine, parallelLine: parallelLine, fillPolygon: fillPolygon)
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
        guard let geom = Self.visibleGeometry(for: drawing, mapper: mapper) else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.clip(to: mapper.viewport.mainChartFrame)

        let rgba = DrawingColorResolver.resolve(drawing.colorToken, scheme: scheme, skin: skin)
        if geom.fillPolygon.count >= 3 {
            ctx.setFillColor(CGColor(
                srgbRed: CGFloat(rgba.red),
                green: CGFloat(rgba.green),
                blue: CGFloat(rgba.blue),
                alpha: Self.fillOpacity(for: scheme)
            ))
            ctx.beginPath()
            ctx.move(to: geom.fillPolygon[0])
            for pt in geom.fillPolygon.dropFirst() {
                ctx.addLine(to: pt)
            }
            ctx.closePath()
            ctx.fillPath()
        }

        ctx.setStrokeColor(CGColor(
            srgbRed: CGFloat(rgba.red),
            green: CGFloat(rgba.green),
            blue: CGFloat(rgba.blue),
            alpha: CGFloat(rgba.alpha)
        ))
        ctx.setLineWidth(HorizontalLineTool.lineWidth(forThickness: drawing.thickness))
        let dash = HorizontalLineTool.dashPattern(for: drawing.lineStyle)
        ctx.setLineDash(phase: 0, lengths: dash)

        for seg in [geom.mainLine, geom.parallelLine].compactMap({ $0 }) {
            ctx.move(to: seg.start)
            ctx.addLine(to: seg.end)
            ctx.strokePath()
        }
    }

    public func hitTest(point: CGPoint, mapper: CoordinateMapper, drawing: DrawingObject) -> Bool {
        guard let geom = Self.visibleGeometry(for: drawing, mapper: mapper) else { return false }
        for seg in [geom.mainLine, geom.parallelLine].compactMap({ $0 }) {
            if TrendLineTool.distanceFromPoint(point, toSegmentStart: seg.start, end: seg.end) <= Self.hitTolerance {
                return true
            }
        }
        return Self.pointInConvexPolygon(point, polygon: geom.fillPolygon)
    }

    public func isVisible(drawing: DrawingObject, mapper: CoordinateMapper) -> Bool {
        Self.visibleGeometry(for: drawing, mapper: mapper) != nil
    }

    // MARK: - Convex Polygon Helpers

    nonisolated private static func maxProjectionCoordinate(
        p1Proj: CGFloat,
        qStartProj: CGFloat,
        ux: CGFloat,
        uy: CGFloat,
        frame: CGRect
    ) -> CGFloat {
        let corners = [
            CGPoint(x: frame.minX, y: frame.minY),
            CGPoint(x: frame.maxX, y: frame.minY),
            CGPoint(x: frame.maxX, y: frame.maxY),
            CGPoint(x: frame.minX, y: frame.maxY),
        ]
        var maxProj = max(p1Proj, qStartProj)
        for corner in corners {
            let proj = corner.x * ux + corner.y * uy
            if proj > maxProj { maxProj = proj }
        }
        return maxProj + hypot(frame.width, frame.height) + 100
    }

    nonisolated private static func polygonArea(_ polygon: [CGPoint]) -> CGFloat {
        guard polygon.count >= 3 else { return 0 }
        var sum: CGFloat = 0
        for i in polygon.indices {
            let a = polygon[i]
            let b = polygon[(i + 1) % polygon.count]
            sum += a.x * b.y - b.x * a.y
        }
        return abs(sum) * 0.5
    }

    nonisolated private static func clipPolygon(_ polygon: [CGPoint], to frame: CGRect) -> [CGPoint] {
        var pts = polygon
        let clippers: [((CGPoint) -> Bool, (CGPoint, CGPoint) -> CGPoint)] = [
            ({ $0.x >= frame.minX }, { intersectVertical(a: $0, b: $1, x: frame.minX) }),
            ({ $0.x <= frame.maxX }, { intersectVertical(a: $0, b: $1, x: frame.maxX) }),
            ({ $0.y >= frame.minY }, { intersectHorizontal(a: $0, b: $1, y: frame.minY) }),
            ({ $0.y <= frame.maxY }, { intersectHorizontal(a: $0, b: $1, y: frame.maxY) }),
        ]
        for (inside, intersect) in clippers {
            guard !pts.isEmpty else { return [] }
            var output: [CGPoint] = []
            var s = pts[pts.count - 1]
            for e in pts {
                if inside(e) {
                    if !inside(s) { output.append(intersect(s, e)) }
                    output.append(e)
                } else if inside(s) {
                    output.append(intersect(s, e))
                }
                s = e
            }
            pts = output
        }
        return pts
    }

    nonisolated private static func intersectVertical(a: CGPoint, b: CGPoint, x: CGFloat) -> CGPoint {
        let dx = b.x - a.x
        guard dx != 0 else { return CGPoint(x: x, y: a.y) }
        let t = (x - a.x) / dx
        return CGPoint(x: x, y: a.y + t * (b.y - a.y))
    }

    nonisolated private static func intersectHorizontal(a: CGPoint, b: CGPoint, y: CGFloat) -> CGPoint {
        let dy = b.y - a.y
        guard dy != 0 else { return CGPoint(x: a.x, y: y) }
        let t = (y - a.y) / dy
        return CGPoint(x: a.x + t * (b.x - a.x), y: y)
    }

    nonisolated private static func pointInConvexPolygon(_ point: CGPoint, polygon: [CGPoint]) -> Bool {
        guard polygon.count >= 3, Self.polygonArea(polygon) > 1e-3 else { return false }
        var hasPositive = false
        var hasNegative = false
        for i in polygon.indices {
            let a = polygon[i]
            let b = polygon[(i + 1) % polygon.count]
            let cross = (b.x - a.x) * (point.y - a.y) - (b.y - a.y) * (point.x - a.x)
            if cross > 1e-6 { hasPositive = true }
            if cross < -1e-6 { hasNegative = true }
            if hasPositive && hasNegative { return false }
        }
        return true
    }
}
