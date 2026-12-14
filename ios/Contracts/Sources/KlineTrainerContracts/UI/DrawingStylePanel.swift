// Sources/KlineTrainerContracts/UI/DrawingStylePanel.swift
// 1a-iii 切片2 Task3：常驻样式面板 = 「类型行 + 参数」一个整体，由底栏①「类型」键统一开/合。
// 盖在 K 线上的 overlay（遮挡、**不挤压** K 线——布局不变量见 DrawingLayoutInvariantTests）。
// 上下摆放与镜像已由 Task4 接线：`position`/`onTogglePosition` 驱动 .top/.bottom 两态，`body` 据此
// 镜像「参数 ↔ 类型行」两大块顺序；.bottom 形态视觉自上而下 = 参数 → 类型行（类型行贴底栏）。
#if canImport(UIKit)
import SwiftUI

struct DrawingStylePanel: View {
    let session: DrawingSession
    let scheme: AppColorScheme
    var chartSkin: AppChartSkin = .default
    let position: DrawingStylePanelPosition
    let style: DrawingDefaultStyle          // D49 派生值（调用方算）
    let styleEnabled: Bool                  // D65「改样式可用」
    let toolType: DrawingToolType           // D148（P1c-4）：作用域工具类型
    var textStyle: DrawingTextDefaultStyle = DrawingTextDefaultStyle()
    /// codex 整支 R3：传**变更意图**（mutation 闭包），不是完整对象——纯转发，见 `DrawingStyleParams.onChange`。
    let onStyleChange: (@escaping (inout DrawingDefaultStyle) -> Void) -> Void
    var onTextStyleChange: (@escaping (inout DrawingTextDefaultStyle) -> Void) -> Void = { _ in }
    let onSelectTool: (DrawingToolType) -> Void   // D151：类型行工具点击分发
    let onTogglePosition: () -> Void
    var isCompactLandscape: Bool = false
    var isHorizontalSideDocked: Bool = false
    var isVerticalMidlineDocked: Bool = false
    var isPadPortraitSideLocked: Bool = false
    var onToggleHorizontalSide: (() -> Void)?
    var compactLandscapeWidth: CGFloat? = nil

    @ViewBuilder
    private var paramsContent: some View {
        if toolType == .text {
            DrawingTextStyleParams(style: textStyle, enabled: styleEnabled,
                                   scheme: scheme, chartSkin: chartSkin, onChange: onTextStyleChange,
                                   isCompactLandscape: isCompactLandscape)
        } else {
            DrawingStyleParams(style: style, enabled: styleEnabled, toolType: toolType,
                               scheme: scheme, chartSkin: chartSkin, onChange: onStyleChange,
                               isCompactLandscape: isCompactLandscape)
        }
    }

    var body: some View {
        let usesHorizontalSideDock = isCompactLandscape || isHorizontalSideDocked
        // iPad 竖屏双屏靠中线停靠时，把类型行贴向中央分隔线（离手最近）；其余保持既有 .top/.bottom 镜像。
        let typeRowOnTop = usesHorizontalSideDock || (isVerticalMidlineDocked ? (position == .bottom) : (position == .top))
        VStack(spacing: 0) {
            if typeRowOnTop {
                DrawingTypeOverlay(activeTool: session.activeDrawingTool, isDrawMode: session.mode == .draw,
                                   onSelectTool: onSelectTool, onTogglePosition: onTogglePosition,
                                   isCompactLandscape: isCompactLandscape,
                                   isHorizontalSideDocked: isHorizontalSideDocked,
                                   onToggleHorizontalSide: isPadPortraitSideLocked ? onToggleHorizontalSide : nil)
                Divider()
                paramsContent
            } else {
                paramsContent
                Divider()
                DrawingTypeOverlay(activeTool: session.activeDrawingTool, isDrawMode: session.mode == .draw,
                                   onSelectTool: onSelectTool, onTogglePosition: onTogglePosition,
                                   isCompactLandscape: isCompactLandscape,
                                   isHorizontalSideDocked: isHorizontalSideDocked,
                                   onToggleHorizontalSide: isPadPortraitSideLocked ? onToggleHorizontalSide : nil)
            }
        }
        .frame(width: (usesHorizontalSideDock || isPadPortraitSideLocked) ? compactLandscapeWidth : nil, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.secondary.opacity(0.25), lineWidth: 1))
        // 第一道盾：吞掉落在面板上的点击，不穿透到下层图表（第二道盾 = ChartPanelsContainer 经 refreshShields() 写入的 session.shield）。
        // ⭐codex 计划-R1-F2：`.contentShape` 必须**紧贴可见内容**、在任何 padding **之前**——
        //   本视图的边界 == 用户看得见的那块圆角材质，一个像素的透明外边距都不许算进来。
        .contentShape(Rectangle())
        .onTapGesture {}
        // ⚠️**与计划原稿的刻意分歧（上游派发前已明确指出）**：原稿这里要求再挂
        //   `.onAppear { session.setStylePanelVisible(true) }` / `.onDisappear { session.setStylePanelVisible(false) }`
        //   作为 fail-closed 的可见性信号源。但 Task 2（commit a1e420c）hosted 测试实证：`ImageRenderer`
        //   离屏渲染拆除会**多触发一次 `.onDisappear`**（面板逻辑上从未真正消失），若这里自己置位可见性，
        //   刚算好的盾会被这次假消失清空——四个屏蔽差分测试当场假红（见 TrainingView.swift 的
        //   `stylePanelVisible` 大注释）。可见性单一真相已改由 `ChartPanelsContainer.stylePanelVisible`
        //   计算属性 + 三个 PreferenceKey 收敛（`refreshShields()`）统一维护，**不再依赖任何一次性生命周期
        //   事件**。本视图刻意不再持有 onAppear/onDisappear，避免重新引入已被证伪的设计、也避免与
        //   `ChartPanelsContainer` 的单一真相打架（两处都能写 shield，谁后写谁赢）。
        .accessibilityIdentifier("drawingStylePanel")
        // ⚠️**本视图刻意不加 .padding**：离屏边距由调用方在**量完 frame 之后**施加（见 Task3 Step6）。
        //   否则 call-site 的 GeometryReader 量到的是「含 8pt 透明外边距」的框，那圈看不见的边距会被
        //   写进 shield → 图表上出现**看不见的死条**（点了没反应、也画不了线），且上半区时
        //   还与「类型行顶边贴上半 K 线顶边」的对齐语义打架。
    }
}
#endif
