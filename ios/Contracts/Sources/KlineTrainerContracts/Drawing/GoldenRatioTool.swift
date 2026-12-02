// ios/Contracts/Sources/KlineTrainerContracts/Drawing/GoldenRatioTool.swift
// Spec: docs/superpowers/specs/2026-12-02-drawing-tools-P2a-golden-wave-design.md (D168)
//       docs/superpowers/specs/2026-07-04-drawing-tools-expansion-design.md (§5.5, D3)
// 2 锚黄金率（射线 / 线段；不支持直线）：第一锚恒为 0 基准，7 档水平比例线；
// render / hitTest / isVisible / 标注布局共用同一 nonisolated static visibleGeometry（D131）；跨平台仅 CoreGraphics。

import CoreGraphics

@MainActor
public struct GoldenRatioTool: DrawingTool {
    public static var type: DrawingToolType { .golden }
    public var requiredAnchors: ClosedRange<Int> { 2...2 }

    public init() {}

    nonisolated private static let hitTolerance: CGFloat = 8

    /// 7 档比例与碰撞抽稀优先级（数值越小优先级越高）。
    nonisolated public static let ratios: [(ratio: Double, priority: Int)] = [
        (0.0, 0),
        (0.191, 5),
        (0.382, 4),
        (0.5, 2),
        (0.618, 3),
        (0.809, 6),
        (1.0, 1),
    ]

    public struct LevelLine: Equatable, Sendable {
        public let ratio: Double
        public let price: Double
        public let priority: Int
        public let y: CGFloat
        public let start: CGPoint
        public let end: CGPoint

        public init(ratio: Double, price: Double, priority: Int, y: CGFloat, start: CGPoint, end: CGPoint) {
            self.ratio = ratio
            self.price = price
            self.priority = priority
            self.y = y
            self.start = start
            self.end = end
        }
    }

    public struct VisibleGeometry: Equatable, Sendable {
        public let minX: CGFloat
        public let maxX: CGFloat
        public let lines: [LevelLine]

        public init(minX: CGFloat, maxX: CGFloat, lines: [LevelLine]) {
            self.minX = minX
            self.maxX = maxX
            self.lines = lines
        }
    }

    /// 统一可见几何纯函数（render / hitTest / isVisible / 标注布局四者唯一共用，D131）。
    nonisolated public static func visibleGeometry(
        for drawing: DrawingObject,
        mapper: CoordinateMapper
    ) -> VisibleGeometry? {
        guard drawing.anchors.count >= 2 else { return nil }
        switch drawing.lineSubType {
        case .segment, .ray: break
        case .straight: return nil
        }

        let frame = mapper.viewport.mainChartFrame
        guard frame.width > 0, frame.height > 0 else { return nil }

        let a0 = drawing.anchors[0]
        let a1 = drawing.anchors[1]
        let startIdx = mapper.viewport.startIndex
        guard !a0.candleIndex.subtractingReportingOverflow(startIdx).overflow,
              !a1.candleIndex.subtractingReportingOverflow(startIdx).overflow
        else { return nil }

        guard a0.price.isFinite, a1.price.isFinite, a0.price != a1.price else { return nil }

        let x1 = mapper.indexToX(a0.candleIndex)
        let x2 = mapper.indexToX(a1.candleIndex)
        guard x1.isFinite, x2.isFinite else { return nil }

        let minX: CGFloat
        let maxX: CGFloat
        switch drawing.lineSubType {
        case .segment:
            let rawMin = min(x1, x2)
            let rawMax = max(x1, x2)
            guard rawMax > rawMin else { return nil }
            minX = max(frame.minX, rawMin)
            maxX = min(frame.maxX, rawMax)
        case .ray:
            let rawStart = min(x1, x2)
            guard rawStart < frame.maxX else { return nil }
            minX = max(frame.minX, rawStart)
            maxX = frame.maxX
        case .straight:
            return nil
        }
        guard maxX > minX else { return nil }

        let delta = a1.price - a0.price
        var visibleLines: [LevelLine] = []
        visibleLines.reserveCapacity(ratios.count)
        for entry in ratios {
            let price: Double
            if entry.ratio == 0.0 {
                price = a0.price
            } else if entry.ratio == 1.0 {
                price = a1.price
            } else {
                price = a0.price + delta * entry.ratio
            }
            guard price.isFinite else { continue }
            let y = mapper.priceToY(price)
            guard y.isFinite, y >= frame.minY, y <= frame.maxY else { continue }
            visibleLines.append(LevelLine(
                ratio: entry.ratio,
                price: price,
                priority: entry.priority,
                y: y,
                start: CGPoint(x: minX, y: y),
                end: CGPoint(x: maxX, y: y)
            ))
        }

        guard !visibleLines.isEmpty else { return nil }
        return VisibleGeometry(minX: minX, maxX: maxX, lines: visibleLines)
    }

    public func render(
        ctx: CGContext,
        mapper: CoordinateMapper,
        drawing: DrawingObject,
        scheme: AppColorScheme,
        isSelected: Bool
    ) {
        _ = isSelected
        guard let geom = Self.visibleGeometry(for: drawing, mapper: mapper) else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.clip(to: mapper.viewport.mainChartFrame)

        let rgba = DrawingColorResolver.resolve(drawing.colorToken, scheme: scheme)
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

        for line in geom.lines {
            ctx.move(to: line.start)
            ctx.addLine(to: line.end)
            ctx.strokePath()
        }
    }

    public func hitTest(point: CGPoint, mapper: CoordinateMapper, drawing: DrawingObject) -> Bool {
        guard let geom = Self.visibleGeometry(for: drawing, mapper: mapper) else { return false }
        return geom.lines.contains { line in
            TrendLineTool.distanceFromPoint(point, toSegmentStart: line.start, end: line.end) <= Self.hitTolerance
        }
    }

    public func isVisible(drawing: DrawingObject, mapper: CoordinateMapper) -> Bool {
        Self.visibleGeometry(for: drawing, mapper: mapper) != nil
    }
}
