// ios/Contracts/Sources/KlineTrainerContracts/Drawing/RectTool.swift
// Spec: docs/superpowers/specs/2026-07-04-drawing-tools-expansion-design.md (§5.11, §3.1)
//       docs/superpowers/specs/2026-08-25-drawing-tools-P1c-split-addendum.md (§6, D108)
//       docs/superpowers/plans/2026-12-01-drawing-p1c-5-channel-rect.md
// 2 锚箱体（任意对角归一化为正矩形、无线型子类、极淡填充）；
// render / hitTest / isVisible 共用同一 visibleGeometry（D131）；跨平台仅 CoreGraphics。

import CoreGraphics

@MainActor
public struct RectTool: DrawingTool {
    public static var type: DrawingToolType { .rect }
    public var requiredAnchors: ClosedRange<Int> { 2...2 }

    public init() {}

    /// 命中容差（点），与水平线/趋势线保持一致。
    private static let hitTolerance: CGFloat = 8

    public struct VisibleGeometry: Equatable {
        public let rawRect: CGRect
        public let clippedFillRect: CGRect
        public let visibleEdges: [(start: CGPoint, end: CGPoint)]

        public static func == (lhs: VisibleGeometry, rhs: VisibleGeometry) -> Bool {
            lhs.rawRect == rhs.rawRect &&
            lhs.clippedFillRect == rhs.clippedFillRect &&
            lhs.visibleEdges.count == rhs.visibleEdges.count &&
            zip(lhs.visibleEdges, rhs.visibleEdges).allSatisfy {
                $0.start == $1.start && $0.end == $1.end
            }
        }
    }

    /// Q6：箱体极淡填充带昼夜不透明度（与线色同一 colorToken）。
    nonisolated static func fillOpacity(for scheme: AppColorScheme) -> CGFloat {
        scheme == .dark ? 0.18 : 0.07
    }

    /// 统一可见几何纯函数（render / hitTest / isVisible 三者唯一共用，D131）。
    nonisolated static func visibleGeometry(
        for drawing: DrawingObject,
        mapper: CoordinateMapper
    ) -> VisibleGeometry? {
        guard drawing.anchors.count >= 2 else { return nil }
        let a0 = drawing.anchors[0]
        let a1 = drawing.anchors[1]
        let startIdx = mapper.viewport.startIndex
        guard !a0.candleIndex.subtractingReportingOverflow(startIdx).overflow,
              !a1.candleIndex.subtractingReportingOverflow(startIdx).overflow
        else { return nil }

        let frame = mapper.viewport.mainChartFrame
        guard frame.width > 0, frame.height > 0 else { return nil }

        let p1 = CGPoint(x: mapper.indexToX(a0.candleIndex), y: mapper.priceToY(a0.price))
        let p2 = CGPoint(x: mapper.indexToX(a1.candleIndex), y: mapper.priceToY(a1.price))
        guard p1.x.isFinite, p1.y.isFinite, p2.x.isFinite, p2.y.isFinite else { return nil }

        let minX = min(p1.x, p2.x)
        let maxX = max(p1.x, p2.x)
        let minY = min(p1.y, p2.y)
        let maxY = max(p1.y, p2.y)
        let width = maxX - minX
        let height = maxY - minY
        // 重合点与 1D 零宽/零高退化一律 fail-closed。
        guard width > 0, height > 0 else { return nil }

        let rawRect = CGRect(x: minX, y: minY, width: width, height: height)
        let clippedFillRect = rawRect.intersection(frame)
        guard !clippedFillRect.isNull, !clippedFillRect.isEmpty else { return nil }

        let tl = CGPoint(x: minX, y: minY)
        let tr = CGPoint(x: maxX, y: minY)
        let br = CGPoint(x: maxX, y: maxY)
        let bl = CGPoint(x: minX, y: maxY)
        // 仅裁剪并描边真实矩形四边，绝不在视口边缘伪造假边框。
        let visibleEdges = [(tl, tr), (tr, br), (br, bl), (bl, tl)].compactMap { edge in
            TrendLineTool.clipSegmentPoints(p1: edge.0, p2: edge.1, subType: .segment, frame: frame)
        }

        return VisibleGeometry(
            rawRect: rawRect,
            clippedFillRect: clippedFillRect,
            visibleEdges: visibleEdges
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
        guard let geom = Self.visibleGeometry(for: drawing, mapper: mapper) else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.clip(to: mapper.viewport.mainChartFrame)

        let rgba = DrawingColorResolver.resolve(drawing.colorToken, scheme: scheme, skin: skin)
        ctx.setFillColor(CGColor(
            srgbRed: CGFloat(rgba.red),
            green: CGFloat(rgba.green),
            blue: CGFloat(rgba.blue),
            alpha: Self.fillOpacity(for: scheme)
        ))
        ctx.fill(geom.clippedFillRect)

        ctx.setStrokeColor(CGColor(
            srgbRed: CGFloat(rgba.red),
            green: CGFloat(rgba.green),
            blue: CGFloat(rgba.blue),
            alpha: CGFloat(rgba.alpha)
        ))
        ctx.setLineWidth(HorizontalLineTool.lineWidth(forThickness: drawing.thickness))
        let dash = HorizontalLineTool.dashPattern(for: drawing.lineStyle)
        ctx.setLineDash(phase: 0, lengths: dash)

        for edge in geom.visibleEdges {
            ctx.move(to: edge.start)
            ctx.addLine(to: edge.end)
            ctx.strokePath()
        }
    }

    public func hitTest(point: CGPoint, mapper: CoordinateMapper, drawing: DrawingObject) -> Bool {
        guard let geom = Self.visibleGeometry(for: drawing, mapper: mapper) else { return false }
        if geom.clippedFillRect.contains(point) { return true }
        return geom.visibleEdges.contains { edge in
            TrendLineTool.distanceFromPoint(point, toSegmentStart: edge.start, end: edge.end) <= Self.hitTolerance
        }
    }

    public func isVisible(drawing: DrawingObject, mapper: CoordinateMapper) -> Bool {
        Self.visibleGeometry(for: drawing, mapper: mapper) != nil
    }
}
