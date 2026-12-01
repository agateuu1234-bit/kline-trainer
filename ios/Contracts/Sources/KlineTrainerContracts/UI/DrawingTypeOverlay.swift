// ios/Contracts/Sources/KlineTrainerContracts/UI/DrawingTypeOverlay.swift
// 1a-iii 切片1 Task2：类型行改 overlay（不占 chartPanels VStack 高度，浮在图表上方，`.overlay(alignment: .bottom)`
// 挂在 TrainingView.chartPanels）。P1c-4（D151）扩展为展示全部已实现双工具 `[.horizontal, .trend]`；
// D19：仍不 ship 未接线工具与 ②–⑤ 槽位。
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

    var body: some View {
        HStack(spacing: 12) {
            ForEach([DrawingToolType.horizontal, .trend], id: \.self) { t in
                let isLit = isDrawMode && activeTool == t
                Button { onSelectTool(t) } label: {
                    Image(systemName: t == .horizontal ? "minus" : "line.diagonal")
                        .frame(width: 40, height: 32)
                        .overlay(RoundedRectangle(cornerRadius: 6)
                            .stroke(isLit ? Color.accentColor : Color.secondary.opacity(0.35),
                                    lineWidth: 1.5))
                        .foregroundStyle(isLit ? Color.accentColor : Color.secondary)
                }
                .accessibilityLabel(t == .horizontal ? "水平线" : "趋势线")
                .accessibilityValue(isDrawMode ? (isLit ? "画线态（当前工具）" : "画线态（未激活）") : "选择态")
            }
            Spacer()
            Button(action: onTogglePosition) {
                Image(systemName: "arrow.up.arrow.down")
                    .frame(width: 32, height: 32)
                    .foregroundStyle(Color.secondary)
            }
            .accessibilityLabel("切换面板位置")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity)
    }
}
#endif
