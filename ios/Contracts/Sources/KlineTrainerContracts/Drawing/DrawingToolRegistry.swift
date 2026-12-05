// ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingToolRegistry.swift
// Spec: docs/superpowers/specs/2026-11-27-drawing-tools-P1c-4-trendline-design.md (D145)
// 跨平台工具注册表单一真相：渲染（KLineView.drawingTools）、命中、输入锚数（DefaultDrawingInputController）
// 与编辑路由（DrawingEditRouter.isDrawingVisible）共用。无 UIKit 依赖。

import CoreGraphics

@MainActor
public enum DrawingToolRegistry {
    public static let tools: [DrawingToolType: any DrawingTool] = [
        .horizontal: HorizontalLineTool(),
        .trend: TrendLineTool(),
        .channel: ChannelTool(),
        .rect: RectTool(),
        .polyline: PolylineTool(),
        .golden: GoldenRatioTool(),
        .wave: WaveRulerTool(),
        .cycle: CycleLineTool(),
        .fib: FibonacciTimeTool(),
        .timeRuler: TimeRulerTool(),
        .text: TextTool(),
    ]
}
