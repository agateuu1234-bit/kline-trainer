// ios/Contracts/Sources/KlineTrainerContracts/UI/DrawingTypeOverlay.swift
// 1a-iii 切片1 Task2：类型行改 overlay（不占 chartPanels VStack 高度，浮在图表上方，`.overlay(alignment: .bottom)`
// 挂在 TrainingView.chartPanels）。P1c-4（D151）与 P1c-5 扩展为展示全部已实现工具
// `[.horizontal, .trend, .channel, .rect, .polyline]`；D19/D22：仍不 ship 未实现工具与未接线槽位。
// 1a-iii 切片2 Task3：本视图现是 `DrawingStylePanel`（常驻面板，替代长按卡片）的类型行子块——展开与否
// 已由 `ChartPanelsContainer` 的挂载条件单独决定（面板存在即展开），本视图不再自判 expanded、也不再持有
// 长按手势（长按弹卡片的设置入口已被常驻面板取代）；第一道命中盾整体上移到 `DrawingStylePanel` 根
// （整块面板统一吞点，留在这里只护住类型行那一条会漏掉参数区）。右端新增 ⇅ 切上/下半区（Task4 已接真行为）。
//
// 双层命中屏蔽（trade-safety-critical：防误画+autosave 幽灵线）：
//   第一道盾 = `DrawingStylePanel` 根 `.contentShape(Rectangle())` + 吞点 `.onTapGesture {}`——挡住直接落在
//     面板上的点击不穿透到下层图表（SwiftUI 手势层面）。
//   第二道盾 = `ChartPanelsContainer` 把 `DrawingStylePanel`（经 GeometryReader）的 frame 与两个面板 frame
//     求交，写入 `DrawingSession.shield`（面板局部坐标三态），`ChartContainerView.handleDrawingTap` 据此
//     拒绝命中（输入层面，可单测）。
#if canImport(UIKit)
import SwiftUI

struct DrawingTypeOverlay: View {
    /// D38/D57/D151：图标点亮 = 画线态且等于当前激活工具（视图层不碰 `activeDrawingTool` 真相，由调用方传入）。
    let activeTool: DrawingToolType?
    let isDrawMode: Bool
    let onSelectTool: (DrawingToolType) -> Void   // D151：点亮工具退入 `.select`；换工具切换工具并丢 pending
    let onTogglePosition: () -> Void              // 1a-iii 切片2 Task3：⇅ 切换面板上/下半区
    var isCompactLandscape: Bool = false
    var isHorizontalSideDocked: Bool = false
    var onToggleHorizontalSide: (() -> Void)? = nil

    private var usesHorizontalSideDock: Bool {
        isCompactLandscape || isHorizontalSideDocked
    }

    static let row1Tools: [DrawingToolType] = [.horizontal, .trend, .channel, .rect, .polyline, .golden]
    static let row2Tools: [DrawingToolType] = [.wave, .cycle, .fib, .timeRuler, .text]

    var body: some View {
        VStack(alignment: .leading, spacing: isCompactLandscape ? 4 : 6) {
            HStack(spacing: isCompactLandscape ? 5 : 8) {
                ForEach(Self.row1Tools, id: \.self) { toolButton($0) }
            }
            HStack(spacing: isCompactLandscape ? 5 : 8) {
                ForEach(Self.row2Tools, id: \.self) { toolButton($0) }
                if isCompactLandscape {
                    Spacer(minLength: 4)
                } else {
                    Spacer()
                }
                if let onToggleHorizontalSide, !usesHorizontalSideDock {
                    Button(action: onToggleHorizontalSide) {
                        Image(systemName: "arrow.left.arrow.right")
                            .frame(width: 30, height: 32)
                            .foregroundStyle(Color.secondary)
                    }
                    .accessibilityLabel("切换面板左右位置")
                }
                Button(action: onTogglePosition) {
                    Image(systemName: usesHorizontalSideDock ? "arrow.left.arrow.right" : "arrow.up.arrow.down")
                        .frame(width: isCompactLandscape ? 32 : 32, height: isCompactLandscape ? 26 : 32)
                        .foregroundStyle(Color.secondary)
                }
                .accessibilityLabel(usesHorizontalSideDock ? "切换面板左右位置" : "切换面板位置")
            }
        }
        .padding(.horizontal, isCompactLandscape ? 8 : 10)
        .padding(.vertical, isCompactLandscape ? 4 : 6)
        .frame(maxWidth: usesHorizontalSideDock ? nil : .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func toolButton(_ t: DrawingToolType) -> some View {
        let isLit = isDrawMode && activeTool == t
        Button { onSelectTool(t) } label: {
            Self.toolIcon(for: t)
                .frame(width: isCompactLandscape ? 36 : 38, height: isCompactLandscape ? 26 : 30)
                .overlay(RoundedRectangle(cornerRadius: 6)
                    .stroke(isLit ? Color.accentColor : Color.secondary.opacity(0.35),
                            lineWidth: 1.5))
                .foregroundStyle(isLit ? Color.accentColor : Color.secondary)
        }
        .accessibilityLabel(Self.toolAccessibilityLabel(for: t))
        .accessibilityValue(isDrawMode ? (isLit ? "画线态（当前工具）" : "画线态（未激活）") : "选择态")
    }

    @ViewBuilder
    static func toolIcon(for tool: DrawingToolType) -> some View {
        switch tool {
        case .horizontal:
            Image(systemName: "minus")
        case .trend:
            Image(systemName: "line.diagonal")
        case .channel:
            Canvas { ctx, size in
                let w = size.width
                let h = size.height
                var p = Path()
                p.move(to: CGPoint(x: w * 0.14, y: h * 0.80))
                p.addLine(to: CGPoint(x: w * 0.72, y: h * 0.20))
                p.move(to: CGPoint(x: w * 0.28, y: h * 0.88))
                p.addLine(to: CGPoint(x: w * 0.86, y: h * 0.28))
                ctx.stroke(p, with: .style(.foreground),
                           style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
            }
            .frame(width: 16, height: 16)
        case .rect:
            Image(systemName: "rectangle")
        case .polyline:
            Canvas { ctx, size in
                let w = size.width
                let h = size.height
                var p = Path()
                p.move(to: CGPoint(x: w * 0.12, y: h * 0.72))
                p.addLine(to: CGPoint(x: w * 0.38, y: h * 0.25))
                p.addLine(to: CGPoint(x: w * 0.64, y: h * 0.65))
                p.addLine(to: CGPoint(x: w * 0.88, y: h * 0.22))
                ctx.stroke(p, with: .style(.foreground),
                           style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            }
            .frame(width: 16, height: 16)
        case .golden:
            Canvas { ctx, size in
                let w = size.width
                let h = size.height
                var p = Path()
                p.move(to: CGPoint(x: w * 0.12, y: h * 0.22))
                p.addLine(to: CGPoint(x: w * 0.88, y: h * 0.22))
                p.move(to: CGPoint(x: w * 0.12, y: h * 0.50))
                p.addLine(to: CGPoint(x: w * 0.88, y: h * 0.50))
                p.move(to: CGPoint(x: w * 0.12, y: h * 0.78))
                p.addLine(to: CGPoint(x: w * 0.88, y: h * 0.78))
                ctx.stroke(p, with: .style(.foreground),
                           style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
            }
            .frame(width: 16, height: 16)
        case .wave:
            Canvas { ctx, size in
                let w = size.width
                let h = size.height
                var wave = Path()
                wave.move(to: CGPoint(x: w * 0.10, y: h * 0.76))
                wave.addLine(to: CGPoint(x: w * 0.38, y: h * 0.26))
                wave.addLine(to: CGPoint(x: w * 0.60, y: h * 0.62))
                ctx.stroke(wave, with: .style(.foreground),
                           style: StrokeStyle(lineWidth: 1.3, lineCap: .round, lineJoin: .round, dash: [2, 1.5]))
                var ruler = Path()
                ruler.move(to: CGPoint(x: w * 0.68, y: h * 0.18))
                ruler.addLine(to: CGPoint(x: w * 0.68, y: h * 0.82))
                ruler.move(to: CGPoint(x: w * 0.56, y: h * 0.26))
                ruler.addLine(to: CGPoint(x: w * 0.88, y: h * 0.26))
                ruler.move(to: CGPoint(x: w * 0.56, y: h * 0.62))
                ruler.addLine(to: CGPoint(x: w * 0.88, y: h * 0.62))
                ctx.stroke(ruler, with: .style(.foreground),
                           style: StrokeStyle(lineWidth: 1.3, lineCap: .round))
            }
            .frame(width: 16, height: 16)
        case .cycle:
            Canvas { ctx, size in
                let w = size.width
                let h = size.height
                var p = Path()
                for rx in [0.16, 0.39, 0.62, 0.85] as [CGFloat] {
                    p.move(to: CGPoint(x: w * rx, y: h * 0.15))
                    p.addLine(to: CGPoint(x: w * rx, y: h * 0.85))
                }
                ctx.stroke(p, with: .style(.foreground),
                           style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
            }
            .frame(width: 16, height: 16)
        case .fib:
            Canvas { ctx, size in
                let w = size.width
                let h = size.height
                var p = Path()
                for rx in [0.14, 0.28, 0.50, 0.84] as [CGFloat] {
                    p.move(to: CGPoint(x: w * rx, y: h * 0.15))
                    p.addLine(to: CGPoint(x: w * rx, y: h * 0.85))
                }
                ctx.stroke(p, with: .style(.foreground),
                           style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
            }
            .frame(width: 16, height: 16)
        case .timeRuler:
            Canvas { ctx, size in
                let w = size.width
                let h = size.height
                var p = Path()
                p.move(to: CGPoint(x: w * 0.12, y: h * 0.50))
                p.addLine(to: CGPoint(x: w * 0.88, y: h * 0.50))
                p.move(to: CGPoint(x: w * 0.12, y: h * 0.28))
                p.addLine(to: CGPoint(x: w * 0.12, y: h * 0.72))
                p.move(to: CGPoint(x: w * 0.88, y: h * 0.28))
                p.addLine(to: CGPoint(x: w * 0.88, y: h * 0.72))
                ctx.stroke(p, with: .style(.foreground),
                           style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
            }
            .frame(width: 16, height: 16)
        case .text:
            Canvas { ctx, size in
                let w = size.width
                let h = size.height
                var p = Path()
                p.move(to: CGPoint(x: w * 0.22, y: h * 0.20))
                p.addLine(to: CGPoint(x: w * 0.78, y: h * 0.20))
                p.addQuadCurve(to: CGPoint(x: w * 0.88, y: h * 0.30), control: CGPoint(x: w * 0.88, y: h * 0.20))
                p.addLine(to: CGPoint(x: w * 0.88, y: h * 0.62))
                p.addQuadCurve(to: CGPoint(x: w * 0.78, y: h * 0.72), control: CGPoint(x: w * 0.88, y: h * 0.72))
                p.addLine(to: CGPoint(x: w * 0.48, y: h * 0.72))
                p.addLine(to: CGPoint(x: w * 0.28, y: h * 0.86))
                p.addLine(to: CGPoint(x: w * 0.32, y: h * 0.72))
                p.addLine(to: CGPoint(x: w * 0.22, y: h * 0.72))
                p.addQuadCurve(to: CGPoint(x: w * 0.12, y: h * 0.62), control: CGPoint(x: w * 0.12, y: h * 0.72))
                p.addLine(to: CGPoint(x: w * 0.12, y: h * 0.30))
                p.addQuadCurve(to: CGPoint(x: w * 0.22, y: h * 0.20), control: CGPoint(x: w * 0.12, y: h * 0.20))
                ctx.stroke(p, with: .style(.foreground),
                           style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
            }
            .frame(width: 16, height: 16)
        default:
            EmptyView()
        }
    }

    static func toolAccessibilityLabel(for tool: DrawingToolType) -> String {
        switch tool {
        case .horizontal: return "水平线"
        case .trend:      return "趋势线"
        case .channel:    return "通道线"
        case .rect:       return "箱体"
        case .polyline:   return "折线"
        case .golden:     return "黄金率"
        case .wave:       return "波浪尺"
        case .cycle:      return "周期线"
        case .fib:        return "斐波那契"
        case .timeRuler:  return "时间尺"
        case .text:       return "标注"
        default:          return tool.rawValue
        }
    }

    static func toolShortLabel(for tool: DrawingToolType) -> String {
        DrawingGlobalDefaults.toolShortLabel(for: tool)
    }
}
#endif
