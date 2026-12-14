// ios/Contracts/Sources/KlineTrainerContracts/Drawing/TextTool.swift
// Spec: docs/superpowers/specs/2026-12-04-drawing-tools-P3-text-tool-design.md (D185)
//       docs/superpowers/specs/2026-07-04-drawing-tools-expansion-design.md (§5.10, §6, D11, D22)
// 纯跨平台文字标注工具：CoreText 排版与软换行、3 种 TextForm、D11 独立可空 tailAnchor、
// 360° 无缝气泡+尾巴闭合路径与同源命中/可见性（D131）；零 UIKit，host swift test 全覆盖。

import Foundation
import CoreGraphics
import CoreText

public struct TextBubbleGeometry: Equatable, Sendable {
    public let bubbleRect: CGRect
    public let textRect: CGRect
    public let tailPoint: CGPoint?
    public let tailBaseA: CGPoint?
    public let tailBaseB: CGPoint?
    public let displayText: String
    public let isPlaceholder: Bool
    public let clampedFontSize: CGFloat

    public init(
        bubbleRect: CGRect,
        textRect: CGRect,
        tailPoint: CGPoint?,
        tailBaseA: CGPoint?,
        tailBaseB: CGPoint?,
        displayText: String,
        isPlaceholder: Bool,
        clampedFontSize: CGFloat
    ) {
        self.bubbleRect = bubbleRect
        self.textRect = textRect
        self.tailPoint = tailPoint
        self.tailBaseA = tailBaseA
        self.tailBaseB = tailBaseB
        self.displayText = displayText
        self.isPlaceholder = isPlaceholder
        self.clampedFontSize = clampedFontSize
    }
}

@MainActor
public struct TextTool: DrawingTool {
    public static var type: DrawingToolType { .text }
    public var requiredAnchors: ClosedRange<Int> { 1...1 }
    nonisolated public static let triggersLoupeOnDrag: Bool = false
    public let triggersLoupeOnDrag: Bool = false

    nonisolated public static let draftPreviewID: DrawingID = "__text_draft_preview__"
    nonisolated public static let placeholderText: String = "输入标注..."

    nonisolated private static let bodyHitPadding: CGFloat = 6
    nonisolated private static let tailHitTolerance: CGFloat = 10
    nonisolated private static let frameHitMargin: CGFloat = 11
    nonisolated private static let maxDisplayLines: CGFloat = 5
    nonisolated private static let maxHeightRatio: CGFloat = 0.45

    public init() {}

    private enum BubbleEdge {
        case top, right, bottom, left
    }

    private struct LayoutStyle {
        let hPad: CGFloat
        let vPad: CGFloat
        let cornerRadius: CGFloat
    }

    nonisolated private static func layoutStyle(for form: TextForm) -> LayoutStyle {
        switch form {
        case .borderTransparent, .borderFilled:
            return LayoutStyle(hPad: 10, vPad: 6, cornerRadius: 7)
        case .plain:
            return LayoutStyle(hPad: 4, vPad: 2, cornerRadius: 4)
        }
    }

    /// 统一可见几何与排版纯函数（render / hitTestBody / hitTestTail / isVisible 唯一真相，D131）。
    nonisolated public static func visibleGeometry(
        drawing: DrawingObject,
        mapper: CoordinateMapper,
        allowEmptyPlaceholder: Bool = false
    ) -> TextBubbleGeometry? {
        let frame = mapper.viewport.mainChartFrame
        guard frame.width >= 24, frame.height >= 16,
              mapper.viewport.geometry.candleStep > 0 else { return nil }

        guard let anchor = drawing.anchors.first, anchor.price.isFinite else { return nil }
        let startIdx = mapper.viewport.startIndex
        guard !anchor.candleIndex.subtractingReportingOverflow(startIdx).overflow else { return nil }

        let anchorX = mapper.indexToX(anchor.candleIndex)
        let anchorY = mapper.priceToY(anchor.price)
        guard anchorX.isFinite, anchorY.isFinite else { return nil }

        let clampedFontSize = DrawingLabelLayout.sanitizedFontSize(drawing.fontSize)
        let trimmed = drawing.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let isPreview = allowEmptyPlaceholder || drawing.id == draftPreviewID
        let displayText: String
        let isPlaceholder: Bool
        if trimmed.isEmpty {
            guard isPreview else { return nil }
            displayText = placeholderText
            isPlaceholder = true
        } else {
            displayText = drawing.text
            isPlaceholder = false
        }

        let style = layoutStyle(for: drawing.textForm)
        let maxBubbleWidth = min(max(frame.width * 0.65, 60), 220)
        let maxTextWidth = max(20, maxBubbleWidth - 2 * style.hPad)
        let lineH = ceil(clampedFontSize * 1.4)
        let maxTextHeight = min(frame.height * maxHeightRatio, lineH * maxDisplayLines)
        guard maxTextWidth > 0, maxTextHeight > 0 else { return nil }

        let font = makeFont(size: clampedFontSize)
        let attrString = makeAttributedString(text: displayText, font: font, color: nil)
        let framesetter = CTFramesetterCreateWithAttributedString(attrString)
        var fitRange = CFRange(location: 0, length: 0)
        let suggested = CTFramesetterSuggestFrameSizeWithConstraints(
            framesetter,
            CFRange(location: 0, length: 0),
            nil,
            CGSize(width: maxTextWidth, height: maxTextHeight),
            &fitRange
        )

        let minHeight = min(lineH, maxTextHeight)
        let textW = min(max(ceil(suggested.width), 20), maxTextWidth)
        let textH = min(max(ceil(suggested.height), minHeight), maxTextHeight)
        let bubbleW = textW + 2 * style.hPad
        let bubbleH = textH + 2 * style.vPad

        let bubbleRect = CGRect(
            x: (anchorX - bubbleW / 2).rounded(),
            y: (anchorY - bubbleH / 2).rounded(),
            width: bubbleW,
            height: bubbleH
        )
        let textRect = bubbleRect.insetBy(dx: style.hPad, dy: style.vPad)

        let tailPoint = projectTailPoint(for: drawing, mapper: mapper)
        let bubbleVisible = bubbleRect.intersects(frame)
        var tailSegmentVisible = false
        if let tp = tailPoint {
            let center = CGPoint(x: bubbleRect.midX, y: bubbleRect.midY)
            tailSegmentVisible = TrendLineTool.clipSegmentPoints(
                p1: center,
                p2: tp,
                subType: .segment,
                frame: frame
            ) != nil
        }
        guard bubbleVisible || tailSegmentVisible else { return nil }

        let tailBase = computeTailAttachment(
            bubbleRect: bubbleRect,
            tailPoint: tailPoint,
            form: drawing.textForm,
            cornerRadius: style.cornerRadius
        )

        return TextBubbleGeometry(
            bubbleRect: bubbleRect,
            textRect: textRect,
            tailPoint: tailPoint,
            tailBaseA: tailBase?.baseA,
            tailBaseB: tailBase?.baseB,
            displayText: displayText,
            isPlaceholder: isPlaceholder,
            clampedFontSize: clampedFontSize
        )
    }

    /// D11 确定性默认尾巴偏移：屏幕右下 `(+28, +34)`，贴右/下边缘时自动翻向左上，产出同周期且可投影的坐标。
    nonisolated public static func defaultTailAnchor(
        from anchor: DrawingAnchor,
        mapper: CoordinateMapper
    ) -> DrawingAnchor {
        let frame = mapper.viewport.mainChartFrame
        let startIdx = mapper.viewport.startIndex
        guard frame.width > 0, frame.height > 0,
              mapper.viewport.geometry.candleStep > 0,
              anchor.price.isFinite,
              !anchor.candleIndex.subtractingReportingOverflow(startIdx).overflow else {
            return anchor
        }

        let anchorX = mapper.indexToX(anchor.candleIndex)
        let anchorY = mapper.priceToY(anchor.price)
        guard anchorX.isFinite, anchorY.isFinite else { return anchor }

        let dx: CGFloat = (anchorX + 28 > frame.maxX - 8) ? -28 : 28
        let dy: CGFloat = (anchorY + 34 > frame.maxY - 8) ? -34 : 34

        let targetX: CGFloat
        if frame.width >= 12 {
            targetX = min(max(anchorX + dx, frame.minX + 6), frame.maxX - 6)
        } else {
            targetX = frame.midX
        }
        let targetY: CGFloat
        if frame.height >= 12 {
            targetY = min(max(anchorY + dy, frame.minY + 6), frame.maxY - 6)
        } else {
            targetY = frame.midY
        }

        let tailIndex = mapper.xToIndex(targetX)
        let tailPrice = mapper.yToPrice(targetY)
        guard tailPrice.isFinite else { return anchor }
        return DrawingAnchor(period: anchor.period, candleIndex: tailIndex, price: tailPrice)
    }

    /// 形式 ② `.borderFilled` 前景文字颜色：7 彩色恒白，自适应 `.black`/`.white` 按昼夜反色。
    nonisolated public static func filledForegroundRGBA(
        token: DrawingColorToken,
        scheme: AppColorScheme,
        skin: AppChartSkin = .default
    ) -> AppColorRGBA {
        guard skin == .normal else {
            let background = DrawingColorResolver.resolve(token, scheme: scheme, skin: skin)
            let white = AppColorRGBA(red: 1, green: 1, blue: 1)
            let black = AppColorRGBA(red: 0, green: 0, blue: 0)
            let whiteContrast = IndicatorColorPalette.contrastRatio(white, background)
            let blackContrast = IndicatorColorPalette.contrastRatio(black, background)
            return whiteContrast >= blackContrast ? white : black
        }
        switch token {
        case .black, .white:
            return scheme == .dark
                ? AppColorRGBA(red: 0, green: 0, blue: 0)
                : AppColorRGBA(red: 1, green: 1, blue: 1)
        case .red, .orange, .yellow, .green, .cyan, .blue, .purple:
            return AppColorRGBA(red: 1, green: 1, blue: 1)
        }
    }

    nonisolated public static func hitTestBody(
        drawing: DrawingObject,
        point: CGPoint,
        mapper: CoordinateMapper,
        allowEmptyPlaceholder: Bool = false
    ) -> Bool {
        guard point.x.isFinite, point.y.isFinite else { return false }
        let frame = mapper.viewport.mainChartFrame
        guard frame.insetBy(dx: -frameHitMargin, dy: -frameHitMargin).contains(point) else {
            return false
        }
        guard let geom = visibleGeometry(
            drawing: drawing,
            mapper: mapper,
            allowEmptyPlaceholder: allowEmptyPlaceholder
        ) else { return false }
        return geom.bubbleRect.insetBy(dx: -bodyHitPadding, dy: -bodyHitPadding).contains(point)
    }

    nonisolated public static func hitTestTail(
        drawing: DrawingObject,
        point: CGPoint,
        mapper: CoordinateMapper,
        allowEmptyPlaceholder: Bool = false
    ) -> Bool {
        guard point.x.isFinite, point.y.isFinite else { return false }
        guard drawing.textForm != .plain else { return false }
        guard let geom = visibleGeometry(
            drawing: drawing,
            mapper: mapper,
            allowEmptyPlaceholder: allowEmptyPlaceholder
        ),
        let tp = geom.tailPoint,
        let a = geom.tailBaseA,
        let b = geom.tailBaseB else { return false }

        if pointInTriangle(point, a: a, b: tp, c: b) {
            return true
        }
        return TrendLineTool.distanceFromPoint(point, toSegmentStart: a, end: tp) <= tailHitTolerance ||
            TrendLineTool.distanceFromPoint(point, toSegmentStart: tp, end: b) <= tailHitTolerance ||
            TrendLineTool.distanceFromPoint(point, toSegmentStart: b, end: a) <= tailHitTolerance
    }

    public func render(
        ctx: CGContext,
        mapper: CoordinateMapper,
        drawing: DrawingObject,
        scheme: AppColorScheme,
        skin: AppChartSkin = .default,
        isSelected: Bool,
        allowEmptyPlaceholder: Bool
    ) {
        guard let geom = Self.visibleGeometry(
            drawing: drawing,
            mapper: mapper,
            allowEmptyPlaceholder: allowEmptyPlaceholder
        ) else { return }

        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.clip(to: mapper.viewport.mainChartFrame)

        let baseRGBA = DrawingColorResolver.resolve(drawing.textColorToken, scheme: scheme, skin: skin)
        let style = Self.layoutStyle(for: drawing.textForm)
        let textAlphaMultiplier: CGFloat = geom.isPlaceholder ? 0.55 : 1.0

        let textRGBA: AppColorRGBA
        switch drawing.textForm {
        case .borderTransparent:
            let path = Self.makeBubblePath(geom: geom, form: drawing.textForm, cornerRadius: style.cornerRadius)
            if isSelected {
                ctx.saveGState()
                ctx.setStrokeColor(Self.cgColor(baseRGBA, alphaMultiplier: 0.22))
                ctx.setLineWidth(4.5)
                ctx.setLineJoin(.round)
                ctx.addPath(path)
                ctx.strokePath()
                ctx.restoreGState()
            }
            ctx.setStrokeColor(Self.cgColor(baseRGBA))
            ctx.setLineWidth(1.5)
            ctx.setLineJoin(.round)
            ctx.addPath(path)
            ctx.strokePath()
            textRGBA = baseRGBA

        case .borderFilled:
            let path = Self.makeBubblePath(geom: geom, form: drawing.textForm, cornerRadius: style.cornerRadius)
            if isSelected {
                ctx.saveGState()
                ctx.setStrokeColor(Self.cgColor(baseRGBA, alphaMultiplier: 0.22))
                ctx.setLineWidth(4.5)
                ctx.setLineJoin(.round)
                ctx.addPath(path)
                ctx.strokePath()
                ctx.restoreGState()
            }
            ctx.setFillColor(Self.cgColor(baseRGBA))
            ctx.addPath(path)
            ctx.fillPath()
            ctx.setStrokeColor(Self.cgColor(baseRGBA))
            ctx.setLineWidth(1.2)
            ctx.setLineJoin(.round)
            ctx.addPath(path)
            ctx.strokePath()
            textRGBA = Self.filledForegroundRGBA(token: drawing.textColorToken, scheme: scheme, skin: skin)

        case .plain:
            if isSelected {
                let outline = CGPath(
                    roundedRect: geom.bubbleRect,
                    cornerWidth: style.cornerRadius,
                    cornerHeight: style.cornerRadius,
                    transform: nil
                )
                ctx.saveGState()
                ctx.setStrokeColor(Self.cgColor(baseRGBA, alphaMultiplier: 0.55))
                ctx.setLineWidth(1.0)
                ctx.setLineDash(phase: 0, lengths: [3, 2])
                ctx.addPath(outline)
                ctx.strokePath()
                ctx.restoreGState()
            }
            textRGBA = baseRGBA
        }

        drawText(
            in: ctx,
            geom: geom,
            textColor: Self.cgColor(textRGBA, alphaMultiplier: textAlphaMultiplier)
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
        render(
            ctx: ctx,
            mapper: mapper,
            drawing: drawing,
            scheme: scheme,
            skin: skin,
            isSelected: isSelected,
            allowEmptyPlaceholder: false
        )
    }

    public func hitTest(point: CGPoint, mapper: CoordinateMapper, drawing: DrawingObject) -> Bool {
        Self.hitTestBody(drawing: drawing, point: point, mapper: mapper) ||
            Self.hitTestTail(drawing: drawing, point: point, mapper: mapper)
    }

    public func isVisible(drawing: DrawingObject, mapper: CoordinateMapper) -> Bool {
        Self.visibleGeometry(drawing: drawing, mapper: mapper, allowEmptyPlaceholder: false) != nil
    }

    // MARK: - Private CoreText & Path Helpers

    nonisolated private static func projectTailPoint(
        for drawing: DrawingObject,
        mapper: CoordinateMapper
    ) -> CGPoint? {
        guard drawing.textForm != .plain,
              let tail = drawing.tailAnchor,
              tail.price.isFinite else { return nil }
        let startIdx = mapper.viewport.startIndex
        guard !tail.candleIndex.subtractingReportingOverflow(startIdx).overflow else { return nil }
        let tx = mapper.indexToX(tail.candleIndex)
        let ty = mapper.priceToY(tail.price)
        guard tx.isFinite, ty.isFinite else { return nil }
        return CGPoint(x: tx, y: ty)
    }

    private struct TailAttachment {
        let edge: BubbleEdge
        let baseA: CGPoint
        let baseB: CGPoint
    }

    nonisolated private static func computeTailAttachment(
        bubbleRect: CGRect,
        tailPoint: CGPoint?,
        form: TextForm,
        cornerRadius: CGFloat
    ) -> TailAttachment? {
        guard form != .plain,
              let tp = tailPoint,
              !bubbleRect.insetBy(dx: -4, dy: -4).contains(tp) else {
            return nil
        }

        let center = CGPoint(x: bubbleRect.midX, y: bubbleRect.midY)
        let dx = tp.x - center.x
        let dy = tp.y - center.y
        let halfW = bubbleRect.width / 2
        let halfH = bubbleRect.height / 2
        guard halfW > 0, halfH > 0, dx != 0 || dy != 0 else { return nil }

        let tX = dx != 0 ? halfW / abs(dx) : CGFloat.infinity
        let tY = dy != 0 ? halfH / abs(dy) : CGFloat.infinity
        let t = min(tX, tY)
        let hit = CGPoint(x: center.x + dx * t, y: center.y + dy * t)

        let r = min(cornerRadius, min(halfW, halfH))
        if tX <= tY {
            let edge: BubbleEdge = dx >= 0 ? .right : .left
            let minSafe = bubbleRect.minY + r
            let maxSafe = bubbleRect.maxY - r
            let span = max(0, maxSafe - minSafe)
            let halfBase = min(min(6.0, max(2.0, span * 0.25)), span * 0.5)
            let cy = min(max(hit.y, minSafe + halfBase), maxSafe - halfBase)
            let x = edge == .right ? bubbleRect.maxX : bubbleRect.minX
            if edge == .right {
                return TailAttachment(
                    edge: edge,
                    baseA: CGPoint(x: x, y: cy - halfBase),
                    baseB: CGPoint(x: x, y: cy + halfBase)
                )
            } else {
                return TailAttachment(
                    edge: edge,
                    baseA: CGPoint(x: x, y: cy + halfBase),
                    baseB: CGPoint(x: x, y: cy - halfBase)
                )
            }
        } else {
            let edge: BubbleEdge = dy >= 0 ? .bottom : .top
            let minSafe = bubbleRect.minX + r
            let maxSafe = bubbleRect.maxX - r
            let span = max(0, maxSafe - minSafe)
            let halfBase = min(min(6.0, max(2.0, span * 0.25)), span * 0.5)
            let cx = min(max(hit.x, minSafe + halfBase), maxSafe - halfBase)
            let y = edge == .bottom ? bubbleRect.maxY : bubbleRect.minY
            if edge == .top {
                return TailAttachment(
                    edge: edge,
                    baseA: CGPoint(x: cx - halfBase, y: y),
                    baseB: CGPoint(x: cx + halfBase, y: y)
                )
            } else {
                return TailAttachment(
                    edge: edge,
                    baseA: CGPoint(x: cx + halfBase, y: y),
                    baseB: CGPoint(x: cx - halfBase, y: y)
                )
            }
        }
    }

    nonisolated private static func makeBubblePath(
        geom: TextBubbleGeometry,
        form: TextForm,
        cornerRadius: CGFloat
    ) -> CGPath {
        let rect = geom.bubbleRect
        let r = min(cornerRadius, min(rect.width, rect.height) / 2)
        guard let attachment = computeTailAttachment(
            bubbleRect: rect,
            tailPoint: geom.tailPoint,
            form: form,
            cornerRadius: cornerRadius
        ),
        let tp = geom.tailPoint else {
            return CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil)
        }

        let path = CGMutablePath()
        path.move(to: CGPoint(x: rect.minX + r, y: rect.minY))

        if attachment.edge == .top {
            path.addLine(to: attachment.baseA)
            path.addLine(to: tp)
            path.addLine(to: attachment.baseB)
        }
        path.addArc(
            tangent1End: CGPoint(x: rect.maxX, y: rect.minY),
            tangent2End: CGPoint(x: rect.maxX, y: rect.minY + r),
            radius: r
        )

        if attachment.edge == .right {
            path.addLine(to: attachment.baseA)
            path.addLine(to: tp)
            path.addLine(to: attachment.baseB)
        }
        path.addArc(
            tangent1End: CGPoint(x: rect.maxX, y: rect.maxY),
            tangent2End: CGPoint(x: rect.maxX - r, y: rect.maxY),
            radius: r
        )

        if attachment.edge == .bottom {
            path.addLine(to: attachment.baseA)
            path.addLine(to: tp)
            path.addLine(to: attachment.baseB)
        }
        path.addArc(
            tangent1End: CGPoint(x: rect.minX, y: rect.maxY),
            tangent2End: CGPoint(x: rect.minX, y: rect.maxY - r),
            radius: r
        )

        if attachment.edge == .left {
            path.addLine(to: attachment.baseA)
            path.addLine(to: tp)
            path.addLine(to: attachment.baseB)
        }
        path.addArc(
            tangent1End: CGPoint(x: rect.minX, y: rect.minY),
            tangent2End: CGPoint(x: rect.minX + r, y: rect.minY),
            radius: r
        )

        path.closeSubpath()
        return path
    }

    private func drawText(in ctx: CGContext, geom: TextBubbleGeometry, textColor: CGColor) {
        let font = Self.makeFont(size: geom.clampedFontSize)
        let attrString = Self.makeAttributedString(text: geom.displayText, font: font, color: textColor)
        let framesetter = CTFramesetterCreateWithAttributedString(attrString)
        let drawBox = CGRect(
            x: 0,
            y: 0,
            width: geom.textRect.width + 1,
            height: geom.textRect.height
        )
        let boxPath = CGPath(rect: drawBox, transform: nil)
        let ctFrame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), boxPath, nil)

        ctx.saveGState()
        ctx.clip(to: geom.textRect)
        ctx.translateBy(x: geom.textRect.minX, y: geom.textRect.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.textMatrix = .identity
        CTFrameDraw(ctFrame, ctx)
        ctx.restoreGState()
    }

    nonisolated private static func makeFont(size: CGFloat) -> CTFont {
        CTFontCreateUIFontForLanguage(.system, size, nil)
            ?? CTFontCreateWithName("HelveticaNeue" as CFString, size, nil)
    }

    nonisolated private static func makeAttributedString(
        text: String,
        font: CTFont,
        color: CGColor?
    ) -> CFAttributedString {
        var lineBreakMode = CTLineBreakMode.byWordWrapping
        let paragraphStyle = withUnsafePointer(to: &lineBreakMode) { ptr in
            var setting = CTParagraphStyleSetting(
                spec: .lineBreakMode,
                valueSize: MemoryLayout<CTLineBreakMode>.size,
                value: ptr
            )
            return CTParagraphStyleCreate(&setting, 1)
        }
        var attrs: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTParagraphStyleAttributeName: paragraphStyle,
        ]
        if let color {
            attrs[kCTForegroundColorAttributeName] = color
        }
        return CFAttributedStringCreate(
            kCFAllocatorDefault,
            text as CFString,
            attrs as CFDictionary
        )
    }

    nonisolated private static func cgColor(_ rgba: AppColorRGBA, alphaMultiplier: CGFloat = 1) -> CGColor {
        CGColor(
            srgbRed: CGFloat(rgba.red),
            green: CGFloat(rgba.green),
            blue: CGFloat(rgba.blue),
            alpha: CGFloat(rgba.alpha) * alphaMultiplier
        )
    }

    nonisolated private static func pointInTriangle(
        _ p: CGPoint,
        a: CGPoint,
        b: CGPoint,
        c: CGPoint
    ) -> Bool {
        func sign(_ p1: CGPoint, _ p2: CGPoint, _ p3: CGPoint) -> CGFloat {
            (p1.x - p3.x) * (p2.y - p3.y) - (p2.x - p3.x) * (p1.y - p3.y)
        }
        let d1 = sign(p, a, b)
        let d2 = sign(p, b, c)
        let d3 = sign(p, c, a)
        let hasNeg = (d1 < 0) || (d2 < 0) || (d3 < 0)
        let hasPos = (d1 > 0) || (d2 > 0) || (d3 > 0)
        return !(hasNeg && hasPos)
    }
}
