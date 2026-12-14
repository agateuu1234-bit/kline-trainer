// ios/Contracts/Sources/KlineTrainerContracts/Drawing/CycleLineTool.swift
// Spec: docs/superpowers/specs/2026-12-03-drawing-tools-P2b-cycle-fib-timeruler-design.md (D176)
// 周期线：2 锚、无节点。等间隔周期竖线贯穿主图顶到底；D108 例外选中柔光晕圈 + 第 2 根中点双向柄。
// 跨平台：仅 CoreGraphics，无 UIKit。

import CoreGraphics

public enum CycleLineHitRole: Equatable, Sendable {
    case secondLine
    case otherLine
}

public struct CycleLineSegment: Equatable, Sendable {
    public let ordinalK: Int
    public let candleIndex: Int
    public let x: CGFloat

    public init(ordinalK: Int, candleIndex: Int, x: CGFloat) {
        self.ordinalK = ordinalK
        self.candleIndex = candleIndex
        self.x = x
    }
}

public struct CycleLineGeometry: Equatable, Sendable {
    public let lines: [CycleLineSegment]
    public let secondLineX: CGFloat?

    public init(lines: [CycleLineSegment], secondLineX: CGFloat?) {
        self.lines = lines
        self.secondLineX = secondLineX
    }
}

@MainActor
public struct CycleLineTool: DrawingTool {
    public static var type: DrawingToolType { .cycle }
    public var requiredAnchors: ClosedRange<Int> { 2...2 }
    nonisolated public static let triggersLoupeOnDrag: Bool = true
    public let triggersLoupeOnDrag: Bool = true

    nonisolated private static let hitTolerance: CGFloat = 11

    public init() {}

    /// 单一纯几何入口（host 可测）：render / hitTest / hitRole / isVisible 与底部序号标注共用。
    /// `step == 0`（同根落锚）严格 fail-closed 返回 nil。
    /// 当传入匹配 `drawing.id` 的 `NodelessDragPreview` 时，仅渲染与底部标注按连续像素偏移平滑预览；
    /// 命中与持久化仍基于整数提交值（松手吸附落盘）。
    nonisolated public static func visibleGeometry(drawing: DrawingObject,
                                                   mapper: CoordinateMapper,
                                                   preview: NodelessDragPreview? = nil) -> CycleLineGeometry? {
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
                                                          preview: NodelessDragPreview) -> CycleLineGeometry? {
        let frame = mapper.viewport.mainChartFrame
        let candleStep = mapper.viewport.geometry.candleStep
        guard drawing.toolType == .cycle,
              frame.width > 0,
              frame.height > 0,
              candleStep.isFinite,
              candleStep > 0,
              preview.translationX.isFinite,
              let baseA1 = preview.baseAnchor1Index else {
            return nil
        }
        let baseA0 = preview.baseAnchor0Index
        guard baseA0 != baseA1 else { return nil }

        let startIdx = mapper.viewport.startIndex
        guard !baseA0.subtractingReportingOverflow(startIdx).overflow else {
            return integerVisibleGeometry(drawing: drawing, mapper: mapper)
        }
        let (baseDiff, diffOv) = baseA1.subtractingReportingOverflow(baseA0)
        guard !diffOv else {
            return integerVisibleGeometry(drawing: drawing, mapper: mapper)
        }

        let baseX0 = mapper.indexToX(baseA0)
        let baseStepPx = CGFloat(baseDiff) * candleStep
        guard baseX0.isFinite, baseStepPx.isFinite else {
            return integerVisibleGeometry(drawing: drawing, mapper: mapper)
        }

        let originX: CGFloat
        let stepPx: CGFloat
        switch preview.mode {
        case .cycleSpacing:
            let rawX1 = baseX0 + baseStepPx + preview.translationX
            let clampedX1 = min(max(rawX1, frame.minX), frame.maxX)
            var candidateStep = clampedX1 - baseX0
            if abs(candidateStep) < candleStep {
                let preferredSign: CGFloat = rawX1 >= baseX0 ? 1 : -1
                let primaryX1 = baseX0 + preferredSign * candleStep
                let fallbackX1 = baseX0 - preferredSign * candleStep
                if primaryX1 >= frame.minX && primaryX1 <= frame.maxX {
                    candidateStep = preferredSign * candleStep
                } else if fallbackX1 >= frame.minX && fallbackX1 <= frame.maxX {
                    candidateStep = -preferredSign * candleStep
                } else {
                    return integerVisibleGeometry(drawing: drawing, mapper: mapper)
                }
            }
            originX = baseX0
            stepPx = candidateStep

        case .translateAll:
            stepPx = baseStepPx
            var shiftedOrigin = baseX0 + preview.translationX
            if stepPx > 0 && shiftedOrigin > frame.maxX {
                shiftedOrigin = frame.maxX
            } else if stepPx < 0 && shiftedOrigin < frame.minX {
                shiftedOrigin = frame.minX
            }
            originX = shiftedOrigin
        }

        guard stepPx.isFinite, abs(stepPx) > 0, originX.isFinite else {
            return integerVisibleGeometry(drawing: drawing, mapper: mapper)
        }

        let dOrigin = Double(originX)
        let dStep = Double(stepPx)
        let kLoFloat: Double
        let kHiFloat: Double
        if stepPx > 0 {
            kLoFloat = floor((Double(frame.minX) - dOrigin) / dStep) - 1
            kHiFloat = ceil((Double(frame.maxX) - dOrigin) / dStep) + 1
        } else {
            kLoFloat = floor((Double(frame.maxX) - dOrigin) / dStep) - 1
            kHiFloat = ceil((Double(frame.minX) - dOrigin) / dStep) + 1
        }
        guard kLoFloat.isFinite, kHiFloat.isFinite else {
            return integerVisibleGeometry(drawing: drawing, mapper: mapper)
        }

        let kLo = max(0, Int(kLoFloat))
        let kHiRaw = Int(kHiFloat)
        let kHi = min(kHiRaw, kLo + 10_000)

        var visibleLines: [CycleLineSegment] = []
        if kLo <= kHi {
            for k in kLo...kHi {
                let rawX = originX + CGFloat(k) * stepPx
                let x = snapPixel(rawX, displayScale: mapper.displayScale)
                guard x.isFinite, x >= frame.minX, x <= frame.maxX else { continue }
                visibleLines.append(CycleLineSegment(ordinalK: k, candleIndex: baseA0, x: x))
            }
        }

        guard !visibleLines.isEmpty else {
            return integerVisibleGeometry(drawing: drawing, mapper: mapper)
        }
        let secondX = visibleLines.first(where: { $0.ordinalK == 1 })?.x
        return CycleLineGeometry(lines: visibleLines, secondLineX: secondX)
    }

    nonisolated private static func integerVisibleGeometry(drawing: DrawingObject,
                                                          mapper: CoordinateMapper) -> CycleLineGeometry? {
        let frame = mapper.viewport.mainChartFrame
        guard drawing.toolType == .cycle,
              drawing.anchors.count >= 2,
              frame.width > 0,
              frame.height > 0,
              mapper.viewport.geometry.candleStep > 0 else {
            return nil
        }

        let a0 = drawing.anchors[0].candleIndex
        let a1 = drawing.anchors[1].candleIndex
        guard a0 != a1 else { return nil }

        let startIdx = mapper.viewport.startIndex
        let idxLo = mapper.xToIndex(frame.minX) - 1
        let idxHi = mapper.xToIndex(frame.maxX) + 1
        guard idxLo <= idxHi else { return nil }

        let (step, stepOverflow) = a1.subtractingReportingOverflow(a0)
        var visibleLines: [CycleLineSegment] = []

        func appendIfVisible(k: Int, candleIndex idx: Int) {
            let (_, subOverflow) = idx.subtractingReportingOverflow(startIdx)
            guard !subOverflow else { return }
            let x = mapper.indexToX(idx)
            guard x.isFinite, x >= frame.minX, x <= frame.maxX else { return }
            visibleLines.append(CycleLineSegment(ordinalK: k, candleIndex: idx, x: x))
        }

        if stepOverflow {
            appendIfVisible(k: 0, candleIndex: a0)
            appendIfVisible(k: 1, candleIndex: a1)
        } else if step > 0 {
            let da0 = Double(a0)
            let dStep = Double(step)
            let kLoRaw = Int(floor((Double(idxLo) - da0) / dStep)) - 1
            let kHiRaw = Int(ceil((Double(idxHi) - da0) / dStep)) + 1
            let kLo = max(0, kLoRaw)
            if kLo <= kHiRaw {
                for k in kLo...kHiRaw {
                    let (delta, mulOv) = step.multipliedReportingOverflow(by: k)
                    let (idx, addOv) = a0.addingReportingOverflow(delta)
                    guard !mulOv, !addOv else { continue }
                    appendIfVisible(k: k, candleIndex: idx)
                }
            }
        } else {
            // step < 0：k >= 0 时 idx 随 k 单调左移递减
            let da0 = Double(a0)
            let dStep = Double(step) // < 0
            let kLoRaw = Int(floor((Double(idxHi) - da0) / dStep)) - 1
            let kHiRaw = Int(ceil((Double(idxLo) - da0) / dStep)) + 1
            let kLo = max(0, kLoRaw)
            if kLo <= kHiRaw {
                for k in kLo...kHiRaw {
                    let (delta, mulOv) = step.multipliedReportingOverflow(by: k)
                    let (idx, addOv) = a0.addingReportingOverflow(delta)
                    guard !mulOv, !addOv else { continue }
                    appendIfVisible(k: k, candleIndex: idx)
                }
            }
        }

        guard !visibleLines.isEmpty else { return nil }
        let secondX = visibleLines.first(where: { $0.ordinalK == 1 })?.x
        return CycleLineGeometry(lines: visibleLines, secondLineX: secondX)
    }

    /// 区分命中「第 2 根（改步长）」还是「其它根（整体平移）」；等距时倾向第 2 根。
    nonisolated public static func hitRole(drawing: DrawingObject,
                                           point: CGPoint,
                                           mapper: CoordinateMapper) -> CycleLineHitRole? {
        let frame = mapper.viewport.mainChartFrame
        guard point.x.isFinite, point.y.isFinite,
              point.y >= frame.minY - hitTolerance,
              point.y <= frame.maxY + hitTolerance,
              let geom = visibleGeometry(drawing: drawing, mapper: mapper) else {
            return nil
        }

        var bestLine: CycleLineSegment?
        var bestDist = CGFloat.greatestFiniteMagnitude
        for line in geom.lines {
            let dist = abs(point.x - line.x)
            guard dist <= hitTolerance else { continue }
            if dist < bestDist || (dist == bestDist && line.ordinalK == 1) {
                bestDist = dist
                bestLine = line
            }
        }
        guard let hit = bestLine else { return nil }
        return hit.ordinalK == 1 ? .secondLine : .otherLine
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

        // 1b-A（D108 例外，绝不用蓝线）：选中态所有可见竖线叠加同色柔光晕圈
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

        // 主体竖线（不填线间背景）
        ctx.setStrokeColor(strokeColor)
        ctx.setLineWidth(baseWidth)
        ctx.setLineCap(.butt)
        ctx.setLineDash(phase: 0, lengths: HorizontalLineTool.dashPattern(for: drawing.lineStyle))
        for line in geom.lines {
            ctx.move(to: CGPoint(x: line.x, y: frame.minY))
            ctx.addLine(to: CGPoint(x: line.x, y: frame.maxY))
            ctx.strokePath()
        }

        // 第 2 根中点自适应前景色双向拖动柄（◂|▸），纯视觉指示，不改 hitTest
        if isSelected, let sx = geom.secondLineX {
            drawSecondLineDragBadge(ctx: ctx, center: CGPoint(x: sx, y: frame.midY),
                                    strokeColor: strokeColor, scheme: scheme)
        }
    }

    private func drawSecondLineDragBadge(ctx: CGContext,
                                         center: CGPoint,
                                         strokeColor: CGColor,
                                         scheme: AppColorScheme) {
        let badgeW: CGFloat = 22
        let badgeH: CGFloat = 16
        let rect = CGRect(x: center.x - badgeW / 2, y: center.y - badgeH / 2, width: badgeW, height: badgeH)
        let bg = scheme == .dark
            ? CGColor(srgbRed: 0.12, green: 0.12, blue: 0.14, alpha: 0.90)
            : CGColor(srgbRed: 0.98, green: 0.98, blue: 0.99, alpha: 0.92)
        let ink = DrawingNodeRenderer.inkRGBA(scheme: scheme)
        let inkColor = CGColor(
            srgbRed: CGFloat(ink.red),
            green: CGFloat(ink.green),
            blue: CGFloat(ink.blue),
            alpha: CGFloat(ink.alpha)
        )

        let path = CGPath(roundedRect: rect, cornerWidth: badgeH / 2, cornerHeight: badgeH / 2, transform: nil)
        ctx.setLineDash(phase: 0, lengths: [])
        ctx.setFillColor(bg)
        ctx.addPath(path)
        ctx.fillPath()

        ctx.setStrokeColor(strokeColor)
        ctx.setLineWidth(1.2)
        ctx.addPath(path)
        ctx.strokePath()

        // 中央竖杠 + 左右微箭头（◂|▸）
        ctx.setStrokeColor(inkColor)
        ctx.setLineWidth(1.3)
        ctx.move(to: CGPoint(x: center.x, y: center.y - 4))
        ctx.addLine(to: CGPoint(x: center.x, y: center.y + 4))
        ctx.strokePath()

        // 左箭头 ◂ 与右箭头 ▸
        ctx.setFillColor(inkColor)
        ctx.move(to: CGPoint(x: center.x - 8, y: center.y))
        ctx.addLine(to: CGPoint(x: center.x - 4, y: center.y - 3))
        ctx.addLine(to: CGPoint(x: center.x - 4, y: center.y + 3))
        ctx.closePath()
        ctx.fillPath()

        ctx.move(to: CGPoint(x: center.x + 8, y: center.y))
        ctx.addLine(to: CGPoint(x: center.x + 4, y: center.y - 3))
        ctx.addLine(to: CGPoint(x: center.x + 4, y: center.y + 3))
        ctx.closePath()
        ctx.fillPath()
    }

    public func hitTest(point: CGPoint, mapper: CoordinateMapper, drawing: DrawingObject) -> Bool {
        Self.hitRole(drawing: drawing, point: point, mapper: mapper) != nil
    }

    public func isVisible(drawing: DrawingObject, mapper: CoordinateMapper) -> Bool {
        Self.visibleGeometry(drawing: drawing, mapper: mapper) != nil
    }
}
