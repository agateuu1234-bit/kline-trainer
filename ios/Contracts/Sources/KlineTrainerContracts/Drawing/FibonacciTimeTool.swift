// ios/Contracts/Sources/KlineTrainerContracts/Drawing/FibonacciTimeTool.swift
// Spec: docs/superpowers/specs/2026-12-03-drawing-tools-P2b-cycle-fib-timeruler-design.md (D177)
// 斐波那契时间线：1 锚、无节点。自锚点向右按去重数列 0, 1, 2, 3, 5, 8, 13, 21, 34, 55, 89...
// 贯穿主图顶到底；D108 例外选中柔光晕圈（无句柄、无底色）；显式声明不触发放大镜。
// 跨平台：仅 CoreGraphics，无 UIKit。

import CoreGraphics

public struct FibLineSegment: Equatable, Sendable {
    public let offset: Int
    public let candleIndex: Int
    public let x: CGFloat

    public init(offset: Int, candleIndex: Int, x: CGFloat) {
        self.offset = offset
        self.candleIndex = candleIndex
        self.x = x
    }
}

public struct FibTimeGeometry: Equatable, Sendable {
    public let lines: [FibLineSegment]

    public init(lines: [FibLineSegment]) {
        self.lines = lines
    }
}

@MainActor
public struct FibonacciTimeTool: DrawingTool {
    public static var type: DrawingToolType { .fib }
    public var requiredAnchors: ClosedRange<Int> { 1...1 }
    nonisolated public static let triggersLoupeOnDrag: Bool = false
    public let triggersLoupeOnDrag: Bool = false

    nonisolated private static let hitTolerance: CGFloat = 11

    public init() {}

    /// 生成去重斐波那契偏移序列（`0, 1, 2, 3, 5, 8, 13, 21, 34, 55, 89...`），防整数溢出。
    nonisolated public static func offsetsUpTo(maxOffset: Int) -> [Int] {
        guard maxOffset >= 0 else { return [] }
        var result: [Int] = [0]
        var a = 1
        var b = 2
        while a <= maxOffset {
            result.append(a)
            let (next, overflow) = a.addingReportingOverflow(b)
            a = b
            if overflow { break }
            b = next
        }
        return result
    }

    nonisolated public static func visibleGeometry(drawing: DrawingObject,
                                                   mapper: CoordinateMapper,
                                                   preview: NodelessDragPreview? = nil) -> FibTimeGeometry? {
        if let preview, preview.drawingID == drawing.id {
            return previewVisibleGeometry(drawing: drawing, mapper: mapper, preview: preview)
        }
        return integerVisibleGeometry(drawing: drawing, mapper: mapper)
    }

    nonisolated private static func snapPixel(_ raw: CGFloat, displayScale: CGFloat) -> CGFloat {
        guard displayScale.isFinite, displayScale > 0 else { return raw }
        return (raw * displayScale).rounded(.toNearestOrAwayFromZero) / displayScale
    }

    nonisolated private static func previewVisibleGeometry(drawing: DrawingObject,
                                                          mapper: CoordinateMapper,
                                                          preview: NodelessDragPreview) -> FibTimeGeometry? {
        let frame = mapper.viewport.mainChartFrame
        let candleStep = mapper.viewport.geometry.candleStep
        guard drawing.toolType == .fib,
              !drawing.anchors.isEmpty,
              frame.width > 0,
              frame.height > 0,
              candleStep.isFinite,
              candleStep > 0,
              preview.translationX.isFinite else {
            return nil
        }

        let baseA0 = preview.baseAnchor0Index
        let startIdx = mapper.viewport.startIndex
        guard !baseA0.subtractingReportingOverflow(startIdx).overflow else {
            return integerVisibleGeometry(drawing: drawing, mapper: mapper)
        }

        let baseX0 = mapper.indexToX(baseA0)
        guard baseX0.isFinite else {
            return integerVisibleGeometry(drawing: drawing, mapper: mapper)
        }

        var originX = baseX0 + preview.translationX
        if originX > frame.maxX {
            originX = frame.maxX
        }
        let spanCandles = ceil((frame.maxX - originX) / candleStep) + 1
        guard spanCandles.isFinite, spanCandles >= 0 else {
            return integerVisibleGeometry(drawing: drawing, mapper: mapper)
        }
        let maxOffset = Int(min(spanCandles, Double(Int.max / 2)))

        var visibleLines: [FibLineSegment] = []
        for offset in offsetsUpTo(maxOffset: maxOffset) {
            let rawX = originX + CGFloat(offset) * candleStep
            let x = snapPixel(rawX, displayScale: mapper.displayScale)
            guard x.isFinite, x >= frame.minX, x <= frame.maxX else { continue }
            visibleLines.append(FibLineSegment(offset: offset, candleIndex: baseA0, x: x))
        }

        guard !visibleLines.isEmpty else {
            return integerVisibleGeometry(drawing: drawing, mapper: mapper)
        }
        return FibTimeGeometry(lines: visibleLines)
    }

    nonisolated private static func integerVisibleGeometry(drawing: DrawingObject,
                                                          mapper: CoordinateMapper) -> FibTimeGeometry? {
        let frame = mapper.viewport.mainChartFrame
        guard drawing.toolType == .fib,
              let anchor = drawing.anchors.first,
              frame.width > 0,
              frame.height > 0,
              mapper.viewport.geometry.candleStep > 0 else {
            return nil
        }

        let a0 = anchor.candleIndex
        let rightIdx = mapper.xToIndex(frame.maxX) + 1
        let (span, overflow) = rightIdx.subtractingReportingOverflow(a0)
        let maxOffset: Int
        if overflow {
            // 若 rightIdx - a0 异号溢出：a0 < 0 而 rightIdx >= 0 时跨度超出 Int.max，封顶 Int.max；否则 a0 在右侧外
            guard a0 < 0 else { return nil }
            maxOffset = Int.max
        } else {
            guard span >= 0 else { return nil }
            maxOffset = span
        }

        let startIdx = mapper.viewport.startIndex
        var visibleLines: [FibLineSegment] = []
        for offset in offsetsUpTo(maxOffset: maxOffset) {
            let (idx, addOv) = a0.addingReportingOverflow(offset)
            guard !addOv else { break }
            let (_, subOv) = idx.subtractingReportingOverflow(startIdx)
            guard !subOv else { continue }
            let x = mapper.indexToX(idx)
            guard x.isFinite, x >= frame.minX, x <= frame.maxX else { continue }
            visibleLines.append(FibLineSegment(offset: offset, candleIndex: idx, x: x))
        }

        guard !visibleLines.isEmpty else { return nil }
        return FibTimeGeometry(lines: visibleLines)
    }

    public func render(ctx: CGContext,
                       mapper: CoordinateMapper,
                       drawing: DrawingObject,
                       scheme: AppColorScheme,
                       isSelected: Bool) {
        render(ctx: ctx, mapper: mapper, drawing: drawing, scheme: scheme, skin: .default, isSelected: isSelected, preview: nil)
    }

    public func render(ctx: CGContext,
                       mapper: CoordinateMapper,
                       drawing: DrawingObject,
                       scheme: AppColorScheme,
                       skin: AppChartSkin,
                       isSelected: Bool) {
        render(ctx: ctx, mapper: mapper, drawing: drawing, scheme: scheme, skin: skin, isSelected: isSelected, preview: nil)
    }

    public func render(ctx: CGContext,
                       mapper: CoordinateMapper,
                       drawing: DrawingObject,
                       scheme: AppColorScheme,
                       skin: AppChartSkin = .default,
                       isSelected: Bool,
                       preview: NodelessDragPreview?) {
        guard let geom = Self.visibleGeometry(drawing: drawing, mapper: mapper, preview: preview) else { return }
        let frame = mapper.viewport.mainChartFrame
        let rgba = DrawingColorResolver.resolve(drawing.colorToken, scheme: scheme, skin: skin)
        let strokeColor = CGColor(
            srgbRed: CGFloat(rgba.red),
            green: CGFloat(rgba.green),
            blue: CGFloat(rgba.blue),
            alpha: CGFloat(rgba.alpha)
        )
        let baseWidth = HorizontalLineTool.lineWidth(forThickness: drawing.thickness)

        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.clip(to: frame)

        // 1b-A（D108 例外，绝不用蓝线）：仅同色柔光晕圈，无句柄、无底色
        if isSelected {
            let haloColor = strokeColor.copy(alpha: 0.22) ?? strokeColor
            ctx.setStrokeColor(haloColor)
            ctx.setLineWidth(baseWidth + 5.0)
            ctx.setLineCap(.round)
            ctx.setLineDash(phase: 0, lengths: [])
            for line in geom.lines {
                ctx.move(to: CGPoint(x: line.x, y: frame.minY))
                ctx.addLine(to: CGPoint(x: line.x, y: frame.maxY))
                ctx.strokePath()
            }
        }

        ctx.setStrokeColor(strokeColor)
        ctx.setLineWidth(baseWidth)
        ctx.setLineCap(.butt)
        ctx.setLineDash(phase: 0, lengths: HorizontalLineTool.dashPattern(for: drawing.lineStyle))
        for line in geom.lines {
            ctx.move(to: CGPoint(x: line.x, y: frame.minY))
            ctx.addLine(to: CGPoint(x: line.x, y: frame.maxY))
            ctx.strokePath()
        }
    }

    nonisolated public static func hitsVisibleLine(drawing: DrawingObject,
                                                   point: CGPoint,
                                                   mapper: CoordinateMapper) -> Bool {
        let frame = mapper.viewport.mainChartFrame
        guard point.x.isFinite, point.y.isFinite,
              point.y >= frame.minY - hitTolerance,
              point.y <= frame.maxY + hitTolerance,
              let geom = visibleGeometry(drawing: drawing, mapper: mapper) else {
            return false
        }
        return geom.lines.contains { abs(point.x - $0.x) <= hitTolerance }
    }

    public func hitTest(point: CGPoint, mapper: CoordinateMapper, drawing: DrawingObject) -> Bool {
        Self.hitsVisibleLine(drawing: drawing, point: point, mapper: mapper)
    }

    public func isVisible(drawing: DrawingObject, mapper: CoordinateMapper) -> Bool {
        Self.visibleGeometry(drawing: drawing, mapper: mapper) != nil
    }
}
