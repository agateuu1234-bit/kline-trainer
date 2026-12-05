// SettingsDrawingPreviewCanvas.swift
// 纯 SwiftUI 跨平台实时画线预览画布（host swift test 与 Catalyst / iOS 共享）。
// 线宽与虚线模式复用 DrawingStyleIconSpec；颜色解析复用 DrawingColorResolver。
import SwiftUI

struct SettingsDrawingPreviewCanvas: View {
    let tool: DrawingToolType
    let geometricStyle: DrawingDefaultStyle
    let textStyle: DrawingTextDefaultStyle
    let effectiveScheme: AppColorScheme
    let showKlineBackground: Bool

    private var strokeColor: Color {
        swiftUIColor(from: DrawingColorResolver.resolve(geometricStyle.colorToken, scheme: effectiveScheme))
    }

    private var textColor: Color {
        swiftUIColor(from: DrawingColorResolver.resolve(textStyle.textColorToken, scheme: effectiveScheme))
    }

    private var strokeWidth: CGFloat {
        DrawingStyleIconSpec.iconLineWidth(forThickness: geometricStyle.thickness)
    }

    private var dashPattern: [CGFloat] {
        DrawingStyleIconSpec.dashPattern(for: geometricStyle.lineStyle)
    }

    private var strokeStyle: StrokeStyle {
        StrokeStyle(
            lineWidth: strokeWidth,
            lineCap: .round,
            lineJoin: .round,
            dash: dashPattern
        )
    }

    private var canvasBackground: Color {
        effectiveScheme == .dark
            ? Color(red: 0.08, green: 0.10, blue: 0.14)
            : Color(red: 0.96, green: 0.97, blue: 0.99)
    }

    private var gridColor: Color {
        effectiveScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.08)
    }

    private var upCandleColor: Color {
        Color(
            red: AppPalette.forScheme(effectiveScheme).candleUp.red,
            green: AppPalette.forScheme(effectiveScheme).candleUp.green,
            blue: AppPalette.forScheme(effectiveScheme).candleUp.blue,
            opacity: 0.30
        )
    }

    private var downCandleColor: Color {
        Color(
            red: AppPalette.forScheme(effectiveScheme).candleDown.red,
            green: AppPalette.forScheme(effectiveScheme).candleDown.green,
            blue: AppPalette.forScheme(effectiveScheme).candleDown.blue,
            opacity: 0.30
        )
    }

    var body: some View {
        ZStack {
            Canvas { context, size in
                drawGrid(in: &context, size: size)
                if showKlineBackground {
                    drawSampleCandles(in: &context, size: size)
                }
                if tool != .text {
                    drawToolForeground(in: &context, size: size)
                }
            }
            if tool == .text {
                textPreviewOverlay
            } else {
                toolLabelsOverlay
            }
        }
        .frame(height: 132)
        .frame(maxWidth: .infinity)
        .background(canvasBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(gridColor.opacity(1.5), lineWidth: 1)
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
        // 5 根 A 股红涨绿跌淡色示意 K 线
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

    func drawToolForeground(in context: inout GraphicsContext, size: CGSize) {
        let w = size.width
        let h = size.height
        switch tool {
        case .horizontal:
            let startX: CGFloat
            let showOriginAnchor: Bool
            switch geometricStyle.lineSubType {
            case .ray:
                startX = w * 0.26
                showOriginAnchor = true
            case .segment, .straight:
                startX = 12
                showOriginAnchor = false
            }
            let endX: CGFloat = w - 12
            let y = h * 0.48
            var path = Path()
            path.move(to: CGPoint(x: startX, y: y))
            path.addLine(to: CGPoint(x: endX, y: y))
            context.stroke(path, with: .color(strokeColor), style: strokeStyle)
            if showOriginAnchor {
                drawAnchorDot(in: &context, at: CGPoint(x: startX, y: y))
            }

        case .trend:
            let p1 = CGPoint(x: w * 0.22, y: h * 0.72)
            let p2 = CGPoint(x: w * 0.72, y: h * 0.30)
            drawExtendedLine(in: &context, p1: p1, p2: p2, size: size, subType: geometricStyle.lineSubType)
            drawAnchorDot(in: &context, at: p1)
            drawAnchorDot(in: &context, at: p2)

        case .channel:
            let p1 = CGPoint(x: w * 0.20, y: h * 0.66)
            let p2 = CGPoint(x: w * 0.72, y: h * 0.24)
            let offset: CGFloat = h * 0.24
            let q1 = CGPoint(x: p1.x, y: p1.y + offset)
            let q2 = CGPoint(x: p2.x, y: p2.y + offset)
            let fillPath = Path { p in
                p.move(to: p1); p.addLine(to: p2); p.addLine(to: q2); p.addLine(to: q1); p.closeSubpath()
            }
            context.fill(fillPath, with: .color(strokeColor.opacity(0.10)))
            drawExtendedLine(in: &context, p1: p1, p2: p2, size: size, subType: geometricStyle.lineSubType)
            drawExtendedLine(in: &context, p1: q1, p2: q2, size: size, subType: geometricStyle.lineSubType)
            drawAnchorDot(in: &context, at: p1)
            drawAnchorDot(in: &context, at: p2)

        case .rect:
            let rect = CGRect(x: w * 0.24, y: h * 0.24, width: w * 0.52, height: h * 0.52)
            context.fill(Path(rect), with: .color(strokeColor.opacity(0.12)))
            context.stroke(Path(rect), with: .color(strokeColor), style: strokeStyle)
            drawAnchorDot(in: &context, at: rect.origin)
            drawAnchorDot(in: &context, at: CGPoint(x: rect.maxX, y: rect.maxY))

        case .polyline:
            let pts = [
                CGPoint(x: w * 0.14, y: h * 0.74),
                CGPoint(x: w * 0.36, y: h * 0.36),
                CGPoint(x: w * 0.58, y: h * 0.62),
                CGPoint(x: w * 0.84, y: h * 0.24),
            ]
            var path = Path()
            if let first = pts.first {
                path.move(to: first)
                for pt in pts.dropFirst() { path.addLine(to: pt) }
            }
            context.stroke(path, with: .color(strokeColor), style: strokeStyle)
            pts.forEach { drawAnchorDot(in: &context, at: $0) }

        case .golden, .wave:
            let leftX: CGFloat = w * 0.22
            let rightX: CGFloat
            switch geometricStyle.lineSubType {
            case .ray:
                rightX = w - 12
            case .segment, .straight:
                rightX = w * 0.78
            }
            let topY = h * 0.22
            let bottomY = h * 0.78
            var guide = Path()
            guide.move(to: CGPoint(x: leftX, y: bottomY))
            guide.addLine(to: CGPoint(x: w * 0.52, y: topY))
            context.stroke(guide, with: .color(strokeColor.opacity(0.45)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            for ratio in [0.0, 0.382, 0.618, 1.0] as [CGFloat] {
                let y = bottomY - (bottomY - topY) * ratio
                var level = Path()
                level.move(to: CGPoint(x: leftX, y: y))
                level.addLine(to: CGPoint(x: rightX, y: y))
                context.stroke(level, with: .color(strokeColor), style: strokeStyle)
            }
            drawAnchorDot(in: &context, at: CGPoint(x: leftX, y: bottomY))
            drawAnchorDot(in: &context, at: CGPoint(x: w * 0.52, y: topY))

        case .cycle, .fib:
            let ratios: [CGFloat] = tool == .cycle ? [0.20, 0.42, 0.64, 0.86] : [0.20, 0.33, 0.54, 0.84]
            for rx in ratios {
                var vertical = Path()
                vertical.move(to: CGPoint(x: w * rx, y: 12))
                vertical.addLine(to: CGPoint(x: w * rx, y: h - 12))
                context.stroke(vertical, with: .color(strokeColor), style: strokeStyle)
            }
            drawAnchorDot(in: &context, at: CGPoint(x: w * ratios[0], y: h * 0.50))
            drawAnchorDot(in: &context, at: CGPoint(x: w * ratios[1], y: h * 0.50))

        case .timeRuler:
            let x1 = w * 0.24
            let x2 = w * 0.76
            let midY = h * 0.50
            var path = Path()
            path.move(to: CGPoint(x: x1, y: h * 0.24)); path.addLine(to: CGPoint(x: x1, y: h * 0.76))
            path.move(to: CGPoint(x: x2, y: h * 0.24)); path.addLine(to: CGPoint(x: x2, y: h * 0.76))
            path.move(to: CGPoint(x: x1, y: midY)); path.addLine(to: CGPoint(x: x2, y: midY))
            context.stroke(path, with: .color(strokeColor), style: strokeStyle)
            drawAnchorDot(in: &context, at: CGPoint(x: x1, y: midY))
            drawAnchorDot(in: &context, at: CGPoint(x: x2, y: midY))

        case .text, .ray, .time:
            break
        }
    }

    func drawExtendedLine(
        in context: inout GraphicsContext,
        p1: CGPoint,
        p2: CGPoint,
        size: CGSize,
        subType: LineSubType
    ) {
        let dx = p2.x - p1.x
        let dy = p2.y - p1.y
        guard abs(dx) > 0.001 else { return }
        let startPoint: CGPoint
        let endPoint: CGPoint
        switch subType {
        case .segment:
            startPoint = p1
            endPoint = p2
        case .ray:
            let tEnd = (size.width - 12 - p1.x) / dx
            startPoint = p1
            endPoint = CGPoint(x: size.width - 12, y: p1.y + dy * tEnd)
        case .straight:
            let tStart = (12 - p1.x) / dx
            let tEnd = (size.width - 12 - p1.x) / dx
            startPoint = CGPoint(x: 12, y: p1.y + dy * tStart)
            endPoint = CGPoint(x: size.width - 12, y: p1.y + dy * tEnd)
        }
        var path = Path()
        path.move(to: startPoint)
        path.addLine(to: endPoint)
        context.stroke(path, with: .color(strokeColor), style: strokeStyle)
    }

    func drawAnchorDot(in context: inout GraphicsContext, at point: CGPoint) {
        let rect = CGRect(x: point.x - 3, y: point.y - 3, width: 6, height: 6)
        context.fill(Path(ellipseIn: rect), with: .color(canvasBackground))
        context.stroke(Path(ellipseIn: rect), with: .color(strokeColor), style: StrokeStyle(lineWidth: 1.5))
    }

    @ViewBuilder
    var toolLabelsOverlay: some View {
        let mode = geometricStyle.labelMode
        if mode != .hidden {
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
            case .golden, .wave:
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
                .offset(y: -18)
            case .cycle, .fib:
                HStack {
                    previewTag(tool == .cycle ? "周期 T+10" : "Fib 5")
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

    var textPreviewOverlay: some View {
        let scaledFont = CGFloat(min(max(textStyle.fontSize, 10), 22)) * 0.92
        return Text("支撑位关注")
            .font(.system(size: scaledFont, weight: .semibold))
            .foregroundStyle(textColor)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background {
                switch textStyle.textForm {
                case .borderTransparent:
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(canvasBackground.opacity(0.68))
                case .borderFilled:
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(textColor.opacity(0.16))
                case .plain:
                    Color.clear
                }
            }
            .overlay {
                if textStyle.textForm != .plain {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(textColor, lineWidth: 1.5)
                }
            }
    }
}
