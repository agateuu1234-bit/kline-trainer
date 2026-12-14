// ios/Contracts/Sources/KlineTrainerContracts/Drawing/TimeRulerTool.swift
// P2b 时间尺工具（2 锚，有节点）：水平度量线 + 两端小竖标（D178）。
// D108 选中态绝不变蓝；同根（idx0 == idx1）fail-closed 不可见。

import CoreGraphics

@MainActor
public struct TimeRulerTool: DrawingTool {
    public static var type: DrawingToolType { .timeRuler }
    public var requiredAnchors: ClosedRange<Int> { 2...2 }

    public init() {}

    nonisolated private static let hitTolerance: CGFloat = 11
    nonisolated private static let tickHalfHeight: CGFloat = 8

    /// render / hitTest / isVisible / UIKit 文本分发统一纯函数入口（D131）。
    nonisolated public static func visibleGeometry(
        drawing: DrawingObject,
        mapper: CoordinateMapper
    ) -> TimeRulerGeometry? {
        let frame = mapper.viewport.mainChartFrame
        guard drawing.toolType == .timeRuler,
              drawing.anchors.count >= 2,
              frame.width > 0, frame.height > 0
        else { return nil }

        let a0 = drawing.anchors[0]
        let a1 = drawing.anchors[1]
        guard a0.candleIndex != a1.candleIndex, a0.price.isFinite else { return nil }

        let startIdx = mapper.viewport.startIndex
        guard !a0.candleIndex.subtractingReportingOverflow(startIdx).overflow,
              !a1.candleIndex.subtractingReportingOverflow(startIdx).overflow
        else { return nil }

        let y = mapper.priceToY(a0.price)
        guard y.isFinite, y >= frame.minY, y <= frame.maxY else { return nil }

        let x0 = mapper.indexToX(a0.candleIndex)
        let x1 = mapper.indexToX(a1.candleIndex)
        guard x0.isFinite, x1.isFinite else { return nil }

        let minX = min(x0, x1)
        let maxX = max(x0, x1)
        guard maxX >= frame.minX, minX <= frame.maxX else { return nil }

        let clippedMinX = max(minX, frame.minX)
        let clippedMaxX = min(maxX, frame.maxX)
        let startTickX: CGFloat? = (minX >= frame.minX && minX <= frame.maxX) ? minX : nil
        let endTickX: CGFloat? = (maxX >= frame.minX && maxX <= frame.maxX) ? maxX : nil

        return TimeRulerGeometry(
            y: y,
            clippedMinX: clippedMinX,
            clippedMaxX: clippedMaxX,
            startTickX: startTickX,
            endTickX: endTickX,
            barCount: TimeRulerMetrics.barCount(anchor0: a0, anchor1: a1)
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
        _ = isSelected // D108：选中态绝不变蓝；节点圆点由 DrawingNodeRenderer 统一接管
        guard let geom = Self.visibleGeometry(drawing: drawing, mapper: mapper) else { return }

        let frame = mapper.viewport.mainChartFrame
        let rgba = DrawingColorResolver.resolve(drawing.colorToken, scheme: scheme, skin: skin)
        let strokeColor = CGColor(
            srgbRed: CGFloat(rgba.red),
            green: CGFloat(rgba.green),
            blue: CGFloat(rgba.blue),
            alpha: CGFloat(rgba.alpha)
        )
        let lineWidth = HorizontalLineTool.lineWidth(forThickness: drawing.thickness)
        let dash = HorizontalLineTool.dashPattern(for: drawing.lineStyle)

        ctx.saveGState()
        ctx.setStrokeColor(strokeColor)
        ctx.setLineWidth(lineWidth)
        if dash.isEmpty {
            ctx.setLineDash(phase: 0, lengths: [])
        } else {
            ctx.setLineDash(phase: 0, lengths: dash)
        }
        ctx.move(to: CGPoint(x: geom.clippedMinX, y: geom.y))
        ctx.addLine(to: CGPoint(x: geom.clippedMaxX, y: geom.y))
        ctx.strokePath()

        // 两端小竖标始终用实线，确保数学度量端标清晰不被大虚线间距打断
        let tickTop = max(frame.minY, geom.y - Self.tickHalfHeight)
        let tickBottom = min(frame.maxY, geom.y + Self.tickHalfHeight)
        if tickBottom > tickTop {
            ctx.setLineDash(phase: 0, lengths: [])
            if let sx = geom.startTickX {
                ctx.move(to: CGPoint(x: sx, y: tickTop))
                ctx.addLine(to: CGPoint(x: sx, y: tickBottom))
            }
            if let ex = geom.endTickX {
                ctx.move(to: CGPoint(x: ex, y: tickTop))
                ctx.addLine(to: CGPoint(x: ex, y: tickBottom))
            }
            ctx.strokePath()
        }
        ctx.restoreGState()
    }

    public func hitTest(point: CGPoint, mapper: CoordinateMapper, drawing: DrawingObject) -> Bool {
        guard point.x.isFinite, point.y.isFinite,
              let geom = Self.visibleGeometry(drawing: drawing, mapper: mapper)
        else { return false }

        if TrendLineTool.distanceFromPoint(
            point,
            toSegmentStart: CGPoint(x: geom.clippedMinX, y: geom.y),
            end: CGPoint(x: geom.clippedMaxX, y: geom.y)
        ) <= Self.hitTolerance {
            return true
        }

        let frame = mapper.viewport.mainChartFrame
        let tickTop = max(frame.minY, geom.y - Self.tickHalfHeight)
        let tickBottom = min(frame.maxY, geom.y + Self.tickHalfHeight)
        if let sx = geom.startTickX,
           TrendLineTool.distanceFromPoint(
               point,
               toSegmentStart: CGPoint(x: sx, y: tickTop),
               end: CGPoint(x: sx, y: tickBottom)
           ) <= Self.hitTolerance {
            return true
        }
        if let ex = geom.endTickX,
           TrendLineTool.distanceFromPoint(
               point,
               toSegmentStart: CGPoint(x: ex, y: tickTop),
               end: CGPoint(x: ex, y: tickBottom)
           ) <= Self.hitTolerance {
            return true
        }
        return false
    }

    public func isVisible(drawing: DrawingObject, mapper: CoordinateMapper) -> Bool {
        Self.visibleGeometry(drawing: drawing, mapper: mapper) != nil
    }
}
