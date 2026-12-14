// ios/Contracts/Sources/KlineTrainerContracts/Drawing/WaveRulerTool.swift
// Spec: docs/superpowers/specs/2026-12-02-drawing-tools-P2a-golden-wave-design.md (D169)
//       docs/superpowers/specs/2026-07-04-drawing-tools-expansion-design.md (§5.6, D4)
// 3 锚波浪尺（射线 / 线段；不支持直线）：第三锚恒为 0 基准，竖线与投射方向跟随第一浪 p1→p2；
// p1-p2 / p2-p3 连接线与第 0 根横线恒定使用 [6, 3] 默认虚线（不受 lineStyle 影响）；
// render / hitTest / isVisible / 标注布局共用同一 nonisolated static visibleGeometry（D131）；跨平台仅 CoreGraphics。

import CoreGraphics

@MainActor
public struct WaveRulerTool: DrawingTool {
    public static var type: DrawingToolType { .wave }
    public var requiredAnchors: ClosedRange<Int> { 3...3 }

    public init() {}

    nonisolated private static let hitTolerance: CGFloat = 8
    /// `.segment` 模式鱼骨短横线半宽（全宽 32pt）。
    nonisolated public static let fishboneHalfWidth: CGFloat = 16
    /// `p1-p2`、`p2-p3` 连接线与第 0 根横线恒定虚线模式（`[6, 3]`）。
    nonisolated public static var constantDashPattern: [CGFloat] {
        HorizontalLineTool.dashPattern(for: .dash1)
    }

    /// 9 档比例与碰撞抽稀优先级（数值越小优先级越高）。
    nonisolated public static let ratios: [(ratio: Double, priority: Int)] = [
        (0.0, 0),
        (0.382, 7),
        (0.5, 5),
        (0.618, 3),
        (1.0, 1),
        (1.382, 8),
        (1.5, 6),
        (1.618, 4),
        (2.0, 2),
    ]

    public struct Segment: Equatable, Sendable {
        public let start: CGPoint
        public let end: CGPoint

        public init(start: CGPoint, end: CGPoint) {
            self.start = start
            self.end = end
        }
    }

    public struct LevelLine: Equatable, Sendable {
        public let ratio: Double
        public let price: Double
        public let priority: Int
        public let isConstantDashed: Bool
        public let y: CGFloat
        public let start: CGPoint
        public let end: CGPoint

        public init(
            ratio: Double,
            price: Double,
            priority: Int,
            isConstantDashed: Bool,
            y: CGFloat,
            start: CGPoint,
            end: CGPoint
        ) {
            self.ratio = ratio
            self.price = price
            self.priority = priority
            self.isConstantDashed = isConstantDashed
            self.y = y
            self.start = start
            self.end = end
        }
    }

    public struct VisibleGeometry: Equatable, Sendable {
        public let connectorSegments: [Segment]
        public let spineSegment: Segment?
        public let lines: [LevelLine]

        public init(connectorSegments: [Segment], spineSegment: Segment?, lines: [LevelLine]) {
            self.connectorSegments = connectorSegments
            self.spineSegment = spineSegment
            self.lines = lines
        }
    }

    /// 统一可见几何纯函数（render / hitTest / isVisible / 标注布局四者唯一共用，D131）。
    nonisolated public static func visibleGeometry(
        for drawing: DrawingObject,
        mapper: CoordinateMapper
    ) -> VisibleGeometry? {
        guard drawing.anchors.count >= 3 else { return nil }
        switch drawing.lineSubType {
        case .segment, .ray: break
        case .straight: return nil
        }

        let frame = mapper.viewport.mainChartFrame
        guard frame.width > 0, frame.height > 0 else { return nil }

        let a0 = drawing.anchors[0]
        let a1 = drawing.anchors[1]
        let a2 = drawing.anchors[2]
        let startIdx = mapper.viewport.startIndex
        guard !a0.candleIndex.subtractingReportingOverflow(startIdx).overflow,
              !a1.candleIndex.subtractingReportingOverflow(startIdx).overflow,
              !a2.candleIndex.subtractingReportingOverflow(startIdx).overflow
        else { return nil }

        guard a0.price.isFinite, a1.price.isFinite, a2.price.isFinite, a0.price != a1.price else {
            return nil
        }

        let p1 = CGPoint(x: mapper.indexToX(a0.candleIndex), y: mapper.priceToY(a0.price))
        let p2 = CGPoint(x: mapper.indexToX(a1.candleIndex), y: mapper.priceToY(a1.price))
        let p3 = CGPoint(x: mapper.indexToX(a2.candleIndex), y: mapper.priceToY(a2.price))
        guard p1.x.isFinite, p1.y.isFinite,
              p2.x.isFinite, p2.y.isFinite,
              p3.x.isFinite, p3.y.isFinite
        else { return nil }

        var connectorSegments: [Segment] = []
        for (start, end) in [(p1, p2), (p2, p3)] {
            if let clipped = TrendLineTool.clipSegmentPoints(p1: start, p2: end, subType: .segment, frame: frame) {
                connectorSegments.append(Segment(start: clipped.start, end: clipped.end))
            }
        }

        let horizontalBounds: (minX: CGFloat, maxX: CGFloat)? = {
            switch drawing.lineSubType {
            case .segment:
                let minX = max(frame.minX, p3.x - fishboneHalfWidth)
                let maxX = min(frame.maxX, p3.x + fishboneHalfWidth)
                return maxX > minX ? (minX, maxX) : nil
            case .ray:
                guard p3.x < frame.maxX else { return nil }
                let minX = max(frame.minX, p3.x)
                let maxX = frame.maxX
                return maxX > minX ? (minX, maxX) : nil
            case .straight:
                return nil
            }
        }()

        let wave1Delta = a1.price - a0.price
        var visibleLines: [LevelLine] = []
        if let bounds = horizontalBounds {
            visibleLines.reserveCapacity(ratios.count)
            for entry in ratios {
                let price = entry.ratio == 0.0 ? a2.price : a2.price + wave1Delta * entry.ratio
                guard price.isFinite else { continue }
                let y = mapper.priceToY(price)
                guard y.isFinite, y >= frame.minY, y <= frame.maxY else { continue }
                visibleLines.append(LevelLine(
                    ratio: entry.ratio,
                    price: price,
                    priority: entry.priority,
                    isConstantDashed: entry.ratio == 0.0,
                    y: y,
                    start: CGPoint(x: bounds.minX, y: y),
                    end: CGPoint(x: bounds.maxX, y: y)
                ))
            }
        }

        let spineSegment: Segment? = {
            guard drawing.lineSubType == .segment else { return nil }
            let y0 = mapper.priceToY(a2.price)
            let y2 = mapper.priceToY(a2.price + wave1Delta * 2.0)
            guard y0.isFinite, y2.isFinite else { return nil }
            guard let clipped = TrendLineTool.clipSegmentPoints(
                p1: CGPoint(x: p3.x, y: y0),
                p2: CGPoint(x: p3.x, y: y2),
                subType: .segment,
                frame: frame
            ) else { return nil }
            return Segment(start: clipped.start, end: clipped.end)
        }()

        guard !connectorSegments.isEmpty || spineSegment != nil || !visibleLines.isEmpty else {
            return nil
        }
        return VisibleGeometry(
            connectorSegments: connectorSegments,
            spineSegment: spineSegment,
            lines: visibleLines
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
        ctx.setStrokeColor(CGColor(
            srgbRed: CGFloat(rgba.red),
            green: CGFloat(rgba.green),
            blue: CGFloat(rgba.blue),
            alpha: CGFloat(rgba.alpha)
        ))
        ctx.setLineWidth(HorizontalLineTool.lineWidth(forThickness: drawing.thickness))

        // 第一遍：p1-p2 / p2-p3 连接线与第 0 根横线恒定使用 [6, 3] 默认虚线。
        ctx.setLineDash(phase: 0, lengths: Self.constantDashPattern)
        for seg in geom.connectorSegments {
            ctx.move(to: seg.start)
            ctx.addLine(to: seg.end)
            ctx.strokePath()
        }
        for line in geom.lines where line.isConstantDashed {
            ctx.move(to: line.start)
            ctx.addLine(to: line.end)
            ctx.strokePath()
        }

        // 第二遍：竖直标尺线（若为 .segment）与其余 8 档比例线遵循用户 lineStyle。
        let userDash = HorizontalLineTool.dashPattern(for: drawing.lineStyle)
        if userDash.isEmpty {
            ctx.setLineDash(phase: 0, lengths: [])
        } else {
            ctx.setLineDash(phase: 0, lengths: userDash)
        }
        if let spine = geom.spineSegment {
            ctx.move(to: spine.start)
            ctx.addLine(to: spine.end)
            ctx.strokePath()
        }
        for line in geom.lines where !line.isConstantDashed {
            ctx.move(to: line.start)
            ctx.addLine(to: line.end)
            ctx.strokePath()
        }
    }

    public func hitTest(point: CGPoint, mapper: CoordinateMapper, drawing: DrawingObject) -> Bool {
        guard let geom = Self.visibleGeometry(for: drawing, mapper: mapper) else { return false }
        if geom.lines.contains(where: {
            TrendLineTool.distanceFromPoint(point, toSegmentStart: $0.start, end: $0.end) <= Self.hitTolerance
        }) {
            return true
        }
        if let spine = geom.spineSegment,
           TrendLineTool.distanceFromPoint(point, toSegmentStart: spine.start, end: spine.end) <= Self.hitTolerance {
            return true
        }
        return geom.connectorSegments.contains {
            TrendLineTool.distanceFromPoint(point, toSegmentStart: $0.start, end: $0.end) <= Self.hitTolerance
        }
    }

    public func isVisible(drawing: DrawingObject, mapper: CoordinateMapper) -> Bool {
        Self.visibleGeometry(for: drawing, mapper: mapper) != nil
    }
}
