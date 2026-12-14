// SettingsDrawingPreviewCanvas.swift
// 纯 SwiftUI 跨平台实时画线预览画布（host swift test 与 Catalyst / iOS 共享）。
// 线宽/虚线（DrawingStyleIconSpec）、颜色（DrawingColorResolver）与各工具几何（*Tool）与训练局内 1:1 对齐。
import SwiftUI

struct SettingsDrawingPreviewCanvas: View {
    let tool: DrawingToolType
    let geometricStyle: DrawingDefaultStyle
    let textStyle: DrawingTextDefaultStyle
    let effectiveScheme: AppColorScheme
    var chartSkin: AppChartSkin = .default

    private var resolvedScheme: AppColorScheme {
        chartSkin.effectiveColorScheme(for: effectiveScheme)
    }

    private var palette: AppPalette {
        AppPalette.palette(for: resolvedScheme, skin: chartSkin)
    }

    private var strokeColor: Color {
        swiftUIColor(from: DrawingColorResolver.resolve(geometricStyle.colorToken, scheme: resolvedScheme, skin: chartSkin))
    }

    private var textColor: Color {
        swiftUIColor(from: DrawingColorResolver.resolve(textStyle.textColorToken, scheme: resolvedScheme, skin: chartSkin))
    }

    private var nodeInkColor: Color {
        resolvedScheme == .dark ? .white : .black
    }

    private var strokeWidth: CGFloat {
        DrawingStyleIconSpec.iconLineWidth(forThickness: geometricStyle.thickness)
    }

    private var dashPattern: [CGFloat] {
        DrawingStyleIconSpec.dashPattern(for: geometricStyle.lineStyle)
    }

    /// 对齐 CGContext 默认平头线帽 `.butt`，避免粗虚线在画布内因 `.round` 线帽黏连成实线。
    private var strokeStyle: StrokeStyle {
        StrokeStyle(
            lineWidth: strokeWidth,
            lineCap: .butt,
            lineJoin: .round,
            dash: dashPattern
        )
    }

    /// 几何节点视觉直径按线宽与最细档（7pt / 1.5pt）同比例缩放，对齐 `DrawingNodeGeometry.visualDiameter(forThickness:)`。
    private var geometricNodeDiameter: CGFloat {
        let baseWidth = DrawingStyleIconSpec.iconLineWidth(forThickness: DrawingDefaultStyle.thicknessRange.lowerBound)
        return 7.0 * (strokeWidth / baseWidth)
    }

    private var canvasBackground: Color {
        if chartSkin != .normal {
            return palette.background.swiftUIColor
        }
        return resolvedScheme == .dark
            ? Color(red: 0.08, green: 0.10, blue: 0.14)
            : Color(red: 0.96, green: 0.97, blue: 0.99)
    }

    private var gridColor: Color {
        if chartSkin != .normal {
            return palette.gridLine.swiftUIColor.opacity(0.6)
        }
        return resolvedScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.08)
    }

    private var borderColor: Color {
        if chartSkin != .normal {
            return palette.gridLine.swiftUIColor
        }
        return resolvedScheme == .dark ? Color.white.opacity(0.12) : Color.black.opacity(0.12)
    }

    private var upCandleColor: Color {
        let rgba = palette.candleUp
        return Color(red: rgba.red, green: rgba.green, blue: rgba.blue, opacity: 0.30)
    }

    private var downCandleColor: Color {
        let rgba = palette.candleDown
        return Color(red: rgba.red, green: rgba.green, blue: rgba.blue, opacity: 0.30)
    }

    var body: some View {
        ZStack {
            Canvas { context, size in
                drawGrid(in: &context, size: size)
                drawSampleCandles(in: &context, size: size)
                if tool == .text {
                    drawTextToolForeground(in: &context, size: size)
                } else {
                    drawGeometricToolForeground(in: &context, size: size)
                }
            }
            toolLabelsOverlay
        }
        .frame(height: 132)
        .frame(maxWidth: .infinity)
        .background(canvasBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(borderColor, lineWidth: 1)
        )
    }
}

private extension SettingsDrawingPreviewCanvas {
    func swiftUIColor(from rgba: AppColorRGBA) -> Color {
        Color(red: rgba.red, green: rgba.green, blue: rgba.blue, opacity: rgba.alpha)
    }

    func drawGrid(in context: inout GraphicsContext, size: CGSize) {
        var grid = Path()
        for ratio in [0.24, 0.50, 0.76] as [CGFloat] {
            let y = size.height * ratio
            grid.move(to: CGPoint(x: 10, y: y))
            grid.addLine(to: CGPoint(x: size.width - 10, y: y))
        }
        context.stroke(
            grid,
            with: .color(gridColor),
            style: StrokeStyle(lineWidth: 1, dash: [3, 4])
        )
    }

    func drawSampleCandles(in context: inout GraphicsContext, size: CGSize) {
        let specs: [(x: CGFloat, openY: CGFloat, closeY: CGFloat, highY: CGFloat, lowY: CGFloat, isUp: Bool)] = [
            (0.20, 0.74, 0.58, 0.50, 0.80, true),
            (0.35, 0.60, 0.44, 0.36, 0.68, true),
            (0.50, 0.43, 0.57, 0.34, 0.64, false),
            (0.65, 0.54, 0.31, 0.23, 0.60, true),
            (0.80, 0.34, 0.22, 0.16, 0.42, true),
        ]
        let bodyWidth: CGFloat = min(14, max(9, size.width * 0.038))
        for item in specs {
            let cx = size.width * item.x
            let color = item.isUp ? upCandleColor : downCandleColor
            var wick = Path()
            wick.move(to: CGPoint(x: cx, y: size.height * item.highY))
            wick.addLine(to: CGPoint(x: cx, y: size.height * item.lowY))
            context.stroke(wick, with: .color(color), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))

            let top = min(item.openY, item.closeY) * size.height
            let bottom = max(item.openY, item.closeY) * size.height
            let bodyRect = CGRect(
                x: cx - bodyWidth / 2,
                y: top,
                width: bodyWidth,
                height: max(6, bottom - top)
            )
            context.fill(Path(roundedRect: bodyRect, cornerRadius: 2), with: .color(color))
        }
    }

    func drawGeometricToolForeground(in context: inout GraphicsContext, size: CGSize) {
        let w = size.width
        let h = size.height
        let plotFrame = CGRect(x: 12, y: 12, width: max(1, w - 24), height: max(1, h - 24))

        switch tool {
        case .horizontal:
            let startX: CGFloat
            let nodeX: CGFloat
            switch geometricStyle.lineSubType {
            case .ray:
                startX = w * 0.26
                nodeX = startX
            case .segment, .straight:
                startX = plotFrame.minX
                nodeX = w * 0.42
            }
            let y = h * 0.48
            strokeSegment(in: &context, from: CGPoint(x: startX, y: y), to: CGPoint(x: plotFrame.maxX, y: y))
            drawRealNode(in: &context, at: CGPoint(x: nodeX, y: y), diameter: geometricNodeDiameter)

        case .trend:
            let p1 = CGPoint(x: w * 0.22, y: h * 0.74)
            let p2 = CGPoint(x: w * 0.72, y: h * 0.28)
            drawClippedSegment(in: &context, p1: p1, p2: p2, frame: plotFrame, subType: geometricStyle.lineSubType)
            drawRealNode(in: &context, at: p1, diameter: geometricNodeDiameter)
            drawRealNode(in: &context, at: p2, diameter: geometricNodeDiameter)

        case .channel:
            let p1 = CGPoint(x: w * 0.20, y: h * 0.60)
            let p2 = CGPoint(x: w * 0.72, y: h * 0.22)
            let offset: CGFloat = h * 0.26
            let q1 = CGPoint(x: p1.x, y: p1.y + offset)
            let q2 = CGPoint(x: p2.x, y: p2.y + offset)
            let p3 = CGPoint(x: (q1.x + q2.x) * 0.5, y: (q1.y + q2.y) * 0.5)
            let fillOpacity = ChannelTool.fillOpacity(for: resolvedScheme)
            if let clippedMain = TrendLineTool.clipSegmentPoints(p1: p1, p2: p2, subType: geometricStyle.lineSubType, frame: plotFrame),
               let clippedPar = TrendLineTool.clipSegmentPoints(p1: q1, p2: q2, subType: geometricStyle.lineSubType, frame: plotFrame) {
                let fillPath = Path { p in
                    p.move(to: clippedMain.start)
                    p.addLine(to: clippedMain.end)
                    p.addLine(to: clippedPar.end)
                    p.addLine(to: clippedPar.start)
                    p.closeSubpath()
                }
                context.fill(fillPath, with: .color(strokeColor.opacity(fillOpacity)))
            }
            drawClippedSegment(in: &context, p1: p1, p2: p2, frame: plotFrame, subType: geometricStyle.lineSubType)
            drawClippedSegment(in: &context, p1: q1, p2: q2, frame: plotFrame, subType: geometricStyle.lineSubType)
            drawRealNode(in: &context, at: p1, diameter: geometricNodeDiameter)
            drawRealNode(in: &context, at: p2, diameter: geometricNodeDiameter)
            drawRealNode(in: &context, at: p3, diameter: geometricNodeDiameter)

        case .rect:
            let rect = CGRect(x: w * 0.24, y: h * 0.22, width: w * 0.52, height: h * 0.54)
            context.fill(Path(rect), with: .color(strokeColor.opacity(RectTool.fillOpacity(for: resolvedScheme))))
            context.stroke(Path(rect), with: .color(strokeColor), style: strokeStyle)
            drawRealNode(in: &context, at: rect.origin, diameter: geometricNodeDiameter)
            drawRealNode(in: &context, at: CGPoint(x: rect.maxX, y: rect.maxY), diameter: geometricNodeDiameter)

        case .polyline:
            let pts = [
                CGPoint(x: w * 0.14, y: h * 0.74),
                CGPoint(x: w * 0.36, y: h * 0.34),
                CGPoint(x: w * 0.58, y: h * 0.62),
                CGPoint(x: w * 0.84, y: h * 0.24),
            ]
            var path = Path()
            if let first = pts.first {
                path.move(to: first)
                for pt in pts.dropFirst() { path.addLine(to: pt) }
            }
            context.stroke(path, with: .color(strokeColor), style: strokeStyle)
            pts.forEach { drawRealNode(in: &context, at: $0, diameter: geometricNodeDiameter) }

        case .golden:
            drawGoldenPreview(in: &context, size: size, frame: plotFrame)

        case .wave:
            drawWavePreview(in: &context, size: size, frame: plotFrame)

        case .cycle:
            for rx in [0.18, 0.40, 0.62, 0.84] as [CGFloat] {
                let x = w * rx
                strokeSegment(in: &context, from: CGPoint(x: x, y: plotFrame.minY), to: CGPoint(x: x, y: plotFrame.maxY))
            }

        case .fib:
            for rx in [0.15, 0.205, 0.260, 0.315, 0.425, 0.590, 0.865] as [CGFloat] {
                let x = w * rx
                strokeSegment(in: &context, from: CGPoint(x: x, y: plotFrame.minY), to: CGPoint(x: x, y: plotFrame.maxY))
            }

        case .timeRuler:
            let x1 = w * 0.24
            let x2 = w * 0.76
            let midY = h * 0.56
            strokeSegment(in: &context, from: CGPoint(x: x1, y: midY), to: CGPoint(x: x2, y: midY))
            let tickStyle = StrokeStyle(lineWidth: strokeWidth, lineCap: .butt)
            var ticks = Path()
            ticks.move(to: CGPoint(x: x1, y: midY - 8))
            ticks.addLine(to: CGPoint(x: x1, y: midY + 8))
            ticks.move(to: CGPoint(x: x2, y: midY - 8))
            ticks.addLine(to: CGPoint(x: x2, y: midY + 8))
            context.stroke(ticks, with: .color(strokeColor), style: tickStyle)
            drawRealNode(in: &context, at: CGPoint(x: x1, y: midY), diameter: geometricNodeDiameter)
            drawRealNode(in: &context, at: CGPoint(x: x2, y: midY), diameter: geometricNodeDiameter)

        case .text, .ray, .time:
            break
        }
    }

    func drawGoldenPreview(in context: inout GraphicsContext, size: CGSize, frame: CGRect) {
        let w = size.width
        let h = size.height
        let p1 = CGPoint(x: w * 0.20, y: h * 0.78)
        let p2 = CGPoint(x: w * 0.74, y: h * 0.22)
        let rightX: CGFloat
        switch geometricStyle.lineSubType {
        case .ray:
            rightX = frame.maxX
        case .segment, .straight:
            rightX = p2.x
        }

        let baselineStyle = StrokeStyle(
            lineWidth: GoldenRatioTool.baselineLineWidth,
            lineCap: .butt,
            dash: GoldenRatioTool.baselineDashPattern
        )
        strokeSegment(in: &context, from: CGPoint(x: p1.x, y: p1.y), to: CGPoint(x: rightX, y: p1.y), style: baselineStyle)
        strokeSegment(in: &context, from: CGPoint(x: p1.x, y: p2.y), to: CGPoint(x: rightX, y: p2.y), style: baselineStyle)
        strokeSegment(in: &context, from: p1, to: p2, style: baselineStyle)

        for ratio in [0.382, 0.5, 0.618] as [CGFloat] {
            let y = p1.y + (p2.y - p1.y) * ratio
            strokeSegment(in: &context, from: CGPoint(x: p1.x, y: y), to: CGPoint(x: rightX, y: y))
        }
        drawRealNode(in: &context, at: p1, diameter: geometricNodeDiameter)
        drawRealNode(in: &context, at: p2, diameter: geometricNodeDiameter)
    }

    func drawWavePreview(in context: inout GraphicsContext, size: CGSize, frame: CGRect) {
        let w = size.width
        let h = size.height
        let p1 = CGPoint(x: w * 0.14, y: h * 0.84)
        let p2 = CGPoint(x: w * 0.32, y: h * 0.48)
        let p3 = CGPoint(x: w * 0.48, y: h * 0.74)
        let wave1DeltaY = p2.y - p1.y

        let isRayMode: Bool
        let minX: CGFloat
        let maxX: CGFloat
        switch geometricStyle.lineSubType {
        case .ray:
            isRayMode = true
            minX = p3.x
            maxX = frame.maxX
        case .segment, .straight:
            isRayMode = false
            minX = max(frame.minX, p3.x - WaveRulerTool.fishboneHalfWidth)
            maxX = min(frame.maxX, p3.x + WaveRulerTool.fishboneHalfWidth)
        }

        let constantStyle = StrokeStyle(
            lineWidth: strokeWidth,
            lineCap: .butt,
            lineJoin: .round,
            dash: WaveRulerTool.constantDashPattern
        )
        strokeSegment(in: &context, from: p1, to: p2, style: constantStyle)
        strokeSegment(in: &context, from: p2, to: p3, style: constantStyle)
        strokeSegment(in: &context, from: CGPoint(x: minX, y: p3.y), to: CGPoint(x: maxX, y: p3.y), style: constantStyle)

        if !isRayMode {
            let yTop = p3.y + wave1DeltaY * 1.618
            strokeSegment(in: &context, from: CGPoint(x: p3.x, y: p3.y), to: CGPoint(x: p3.x, y: yTop))
        }
        for ratio in [0.618, 1.0, 1.618] as [CGFloat] {
            let y = p3.y + wave1DeltaY * ratio
            strokeSegment(in: &context, from: CGPoint(x: minX, y: y), to: CGPoint(x: maxX, y: y))
        }

        drawRealNode(in: &context, at: p1, diameter: geometricNodeDiameter)
        drawRealNode(in: &context, at: p2, diameter: geometricNodeDiameter)
        drawRealNode(in: &context, at: p3, diameter: geometricNodeDiameter)
    }

    func drawTextToolForeground(in context: inout GraphicsContext, size: CGSize) {
        let w = size.width
        let h = size.height
        let fontSize = CGFloat(min(
            max(textStyle.fontSize, DrawingTextDefaultStyle.uiFontSizeRange.lowerBound),
            DrawingTextDefaultStyle.uiFontSizeRange.upperBound
        ))
        let fgColor: Color
        switch textStyle.textForm {
        case .borderFilled:
            fgColor = swiftUIColor(
                from: TextTool.filledForegroundRGBA(token: textStyle.textColorToken, scheme: resolvedScheme, skin: chartSkin)
            )
        case .borderTransparent, .plain:
            fgColor = textColor
        }

        let resolvedText = context.resolve(
            Text("支撑位关注")
                .font(.system(size: fontSize))
                .foregroundStyle(fgColor)
        )
        let textSize = resolvedText.measure(in: CGSize(width: w * 0.72, height: h * 0.60))
        let hPad: CGFloat = textStyle.textForm == .plain ? 4 : 10
        let vPad: CGFloat = textStyle.textForm == .plain ? 2 : 6
        let cornerRadius: CGFloat = textStyle.textForm == .plain ? 4 : 7
        let bubbleW = textSize.width + 2 * hPad
        let bubbleH = textSize.height + 2 * vPad
        let centerX = w * 0.52
        let centerY = textStyle.textForm == .plain ? h * 0.50 : h * 0.34
        let bubbleRect = CGRect(
            x: (centerX - bubbleW * 0.5).rounded(),
            y: (centerY - bubbleH * 0.5).rounded(),
            width: bubbleW,
            height: bubbleH
        )
        let tailPoint = CGPoint(x: w * 0.36, y: h * 0.78)

        switch textStyle.textForm {
        case .borderTransparent:
            let bubblePath = makeTextBubblePath(rect: bubbleRect, cornerRadius: cornerRadius, tailPoint: tailPoint)
            context.stroke(
                bubblePath,
                with: .color(textColor),
                style: StrokeStyle(lineWidth: 1.5, lineCap: .butt, lineJoin: .round)
            )
            context.draw(resolvedText, at: CGPoint(x: bubbleRect.midX, y: bubbleRect.midY), anchor: .center)
            drawRealNode(in: &context, at: tailPoint, diameter: 7.0)

        case .borderFilled:
            let bubblePath = makeTextBubblePath(rect: bubbleRect, cornerRadius: cornerRadius, tailPoint: tailPoint)
            context.fill(bubblePath, with: .color(textColor))
            context.stroke(
                bubblePath,
                with: .color(textColor),
                style: StrokeStyle(lineWidth: 1.2, lineCap: .butt, lineJoin: .round)
            )
            context.draw(resolvedText, at: CGPoint(x: bubbleRect.midX, y: bubbleRect.midY), anchor: .center)
            drawRealNode(in: &context, at: tailPoint, diameter: 7.0)

        case .plain:
            context.draw(resolvedText, at: CGPoint(x: bubbleRect.midX, y: bubbleRect.midY), anchor: .center)
        }
    }

    func makeTextBubblePath(rect: CGRect, cornerRadius: CGFloat, tailPoint: CGPoint) -> Path {
        let r = min(cornerRadius, min(rect.width, rect.height) * 0.5)
        let safeMinX = rect.minX + r
        let safeMaxX = rect.maxX - r
        let span = max(0, safeMaxX - safeMinX)
        let halfBase = min(min(6.0, max(2.0, span * 0.25)), span * 0.5)
        let tailCX = min(max(tailPoint.x, safeMinX + halfBase), safeMaxX - halfBase)
        let baseA = CGPoint(x: tailCX + halfBase, y: rect.maxY)
        let baseB = CGPoint(x: tailCX - halfBase, y: rect.maxY)

        var path = Path()
        path.move(to: CGPoint(x: rect.minX + r, y: rect.minY))
        path.addArc(
            tangent1End: CGPoint(x: rect.maxX, y: rect.minY),
            tangent2End: CGPoint(x: rect.maxX, y: rect.minY + r),
            radius: r
        )
        path.addArc(
            tangent1End: CGPoint(x: rect.maxX, y: rect.maxY),
            tangent2End: CGPoint(x: rect.maxX - r, y: rect.maxY),
            radius: r
        )
        if tailPoint.y > rect.maxY + 4 {
            path.addLine(to: baseA)
            path.addLine(to: tailPoint)
            path.addLine(to: baseB)
        }
        path.addArc(
            tangent1End: CGPoint(x: rect.minX, y: rect.maxY),
            tangent2End: CGPoint(x: rect.minX, y: rect.maxY - r),
            radius: r
        )
        path.addArc(
            tangent1End: CGPoint(x: rect.minX, y: rect.minY),
            tangent2End: CGPoint(x: rect.minX + r, y: rect.minY),
            radius: r
        )
        path.closeSubpath()
        return path
    }

    func strokeSegment(
        in context: inout GraphicsContext,
        from start: CGPoint,
        to end: CGPoint,
        style: StrokeStyle? = nil
    ) {
        var path = Path()
        path.move(to: start)
        path.addLine(to: end)
        context.stroke(path, with: .color(strokeColor), style: style ?? strokeStyle)
    }

    func drawClippedSegment(
        in context: inout GraphicsContext,
        p1: CGPoint,
        p2: CGPoint,
        frame: CGRect,
        subType: LineSubType
    ) {
        guard let clipped = TrendLineTool.clipSegmentPoints(p1: p1, p2: p2, subType: subType, frame: frame) else {
            return
        }
        strokeSegment(in: &context, from: clipped.start, to: clipped.end)
    }

    func drawRealNode(in context: inout GraphicsContext, at point: CGPoint, diameter: CGFloat) {
        let rect = CGRect(x: point.x - diameter * 0.5, y: point.y - diameter * 0.5, width: diameter, height: diameter)
        context.fill(Path(ellipseIn: rect), with: .color(nodeInkColor))
    }

    @ViewBuilder
    var toolLabelsOverlay: some View {
        let mode = geometricStyle.labelMode
        if tool == .timeRuler {
            previewTag("12根")
                .offset(y: -14)
        } else if mode != .hidden {
            switch tool {
            case .horizontal:
                HStack {
                    if mode == .left {
                        previewTag("12.48")
                        Spacer()
                    } else {
                        Spacer()
                        previewTag("12.48")
                    }
                }
                .padding(.horizontal, 14)
                .offset(y: -14)
            case .golden:
                HStack {
                    if mode == .left {
                        previewTag("61.8% · 11.92")
                        Spacer()
                    } else {
                        Spacer()
                        previewTag("61.8% · 11.92")
                    }
                }
                .padding(.horizontal, 14)
                .offset(y: -16)
            case .wave:
                HStack {
                    if mode == .left {
                        previewTag("100% · 13.45")
                        Spacer()
                    } else {
                        Spacer()
                        previewTag("100% · 13.45")
                    }
                }
                .padding(.horizontal, 14)
                .offset(y: -26)
            case .cycle:
                HStack {
                    previewTag("周期 2")
                    Spacer()
                }
                .padding(.horizontal, 18)
                .offset(y: -44)
            case .fib:
                HStack {
                    previewTag("Fib 5")
                    Spacer()
                }
                .padding(.horizontal, 18)
                .offset(y: -44)
            default:
                EmptyView()
            }
        }
    }

    func previewTag(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
            .foregroundStyle(strokeColor)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(canvasBackground.opacity(0.88), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .stroke(strokeColor.opacity(0.6), lineWidth: 1)
            )
    }
}
