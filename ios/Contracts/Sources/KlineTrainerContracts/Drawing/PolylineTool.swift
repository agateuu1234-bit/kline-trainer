// ios/Contracts/Sources/KlineTrainerContracts/Drawing/PolylineTool.swift
// Spec: docs/superpowers/specs/2026-12-02-drawing-tools-P1c-6-polyline-design.md (D157)
// 不定锚折线（N >= 2 锚）：逐段按 `.segment` 裁剪（无视 lineSubType、无橡皮筋预览、无标注）；
// render / hitTest / isVisible 严格共用同一 visibleSegments 纯函数（D131）；跨平台仅 CoreGraphics。

import CoreGraphics

@MainActor
public struct PolylineTool: DrawingTool {
    public static var type: DrawingToolType { .polyline }
    public var requiredAnchors: ClosedRange<Int> { 2...Int.max }

    public init() {}

    /// 命中容差（点），与水平线 / 趋势线 / 通道线 / 箱体一致。
    private static let hitTolerance: CGFloat = 8

    /// 统一可见折线段纯函数（render / hitTest / isVisible 三者唯一共用，D131）。
    nonisolated static func visibleSegments(
        for drawing: DrawingObject,
        mapper: CoordinateMapper
    ) -> [(start: CGPoint, end: CGPoint)]? {
        guard drawing.anchors.count >= 2 else { return nil }
        let frame = mapper.viewport.mainChartFrame
        guard frame.width > 0, frame.height > 0 else { return nil }

        let startIdx = mapper.viewport.startIndex
        var points: [CGPoint?] = []
        points.reserveCapacity(drawing.anchors.count)

        for anchor in drawing.anchors {
            guard !anchor.candleIndex.subtractingReportingOverflow(startIdx).overflow else {
                points.append(nil)
                continue
            }
            let x = mapper.indexToX(anchor.candleIndex)
            let y = mapper.priceToY(anchor.price)
            guard x.isFinite, y.isFinite else {
                points.append(nil)
                continue
            }
            points.append(CGPoint(x: x, y: y))
        }

        var segments: [(start: CGPoint, end: CGPoint)] = []
        for i in 0..<(points.count - 1) {
            guard let p1 = points[i], let p2 = points[i + 1],
                  let clipped = TrendLineTool.clipSegmentPoints(
                      p1: p1, p2: p2, subType: .segment, frame: frame
                  )
            else { continue }
            segments.append(clipped)
        }
        return segments.isEmpty ? nil : segments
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
        guard let segments = Self.visibleSegments(for: drawing, mapper: mapper) else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }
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
        for seg in segments {
            ctx.move(to: seg.start)
            ctx.addLine(to: seg.end)
            ctx.strokePath()
        }
    }

    public func hitTest(point: CGPoint, mapper: CoordinateMapper, drawing: DrawingObject) -> Bool {
        guard let segments = Self.visibleSegments(for: drawing, mapper: mapper) else { return false }
        return segments.contains { seg in
            TrendLineTool.distanceFromPoint(point, toSegmentStart: seg.start, end: seg.end) <= Self.hitTolerance
        }
    }

    public func isVisible(drawing: DrawingObject, mapper: CoordinateMapper) -> Bool {
        Self.visibleSegments(for: drawing, mapper: mapper) != nil
    }
}
