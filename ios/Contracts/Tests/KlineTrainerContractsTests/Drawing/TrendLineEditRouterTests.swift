import Testing
import CoreGraphics
@testable import KlineTrainerContracts

@MainActor
@Suite("P1c-4：DrawingEditRouter 泛化、多锚周期、Q16/Q18/Q24、T-Drag 与 T-UI")
struct TrendLineEditRouterTests {

    private func mapper(
        startIndex: Int = 0,
        visibleCount: Int = 80,
        frame: CGRect = CGRect(x: 0, y: 0, width: 800, height: 360)
    ) -> CoordinateMapper {
        CoordinateMapper(
            viewport: ChartViewport(
                startIndex: startIndex,
                visibleCount: visibleCount,
                pixelShift: 0,
                geometry: ChartGeometry(candleStep: 10, candleWidth: 7, gap: 3),
                priceRange: PriceRange(min: 10, max: 20),
                mainChartFrame: frame
            ),
            displayScale: 2.0
        )
    }

    private func engineInDraw(tool: DrawingToolType = .trend) -> TrainingEngine {
        let e = TrainingEngine.preview()
        e.beginDrawingSession(tool: tool)
        e.drawingSession.setViewportMapper(mapper(), panel: .upper)
        return e
    }

    @Test("D145 / D183 / P3 三集等价 + 节点分区：implemented == Registry == toolsWithStyleMatrix == 11，且 toolsWithNodes(9) ⊔ toolsWithoutNodes(2) == 11")
    func fourSetsAreEqual() {
        let expected: Set<DrawingToolType> = [
            .horizontal, .trend, .channel, .rect, .polyline, .golden, .wave, .cycle, .fib, .timeRuler, .text,
        ]
        #expect(DrawingToolType.implemented == expected)
        #expect(Set(DrawingToolRegistry.tools.keys) == expected)
        #expect(DrawingStyleAvailability.toolsWithStyleMatrix == expected)
        #expect(DrawingNodeGeometry.toolsWithNodes.isDisjoint(with: DrawingNodeGeometry.toolsWithoutNodes))
        #expect(DrawingNodeGeometry.toolsWithNodes.union(DrawingNodeGeometry.toolsWithoutNodes) == expected)
    }

    @Test("P2b 创建 fail-closed：.cycle(step==0) 与 .timeRuler(同根) 在提交落盘前被 isDrawingVisible 拒收")
    func p2bCreationFailClosedAndTimeRulerNormalizedHeight() {
        let m = mapper()
        let e = engineInDraw(tool: .cycle)
        let p = e.upperPanel.period
        // .cycle 两锚同根 (step == 0) → 不提交落盘
        e.drawingSession.addAnchor(DrawingAnchor(period: p, candleIndex: 10, price: 15), panel: .upper)
        e.drawingSession.addAnchor(DrawingAnchor(period: p, candleIndex: 10, price: 18), panel: .upper)
        DrawingEditRouter.commitPendingAndSelect(panel: .upper, mapper: m, engine: e)
        #expect(e.drawings.isEmpty)

        // .timeRuler 两锚同根 (N < 2) → 不提交落盘
        e.beginDrawingSession(tool: .timeRuler)
        e.drawingSession.addAnchor(DrawingAnchor(period: p, candleIndex: 12, price: 14), panel: .upper)
        e.drawingSession.addAnchor(DrawingAnchor(period: p, candleIndex: 12, price: 17), panel: .upper)
        DrawingEditRouter.commitPendingAndSelect(panel: .upper, mapper: m, engine: e)
        #expect(e.drawings.isEmpty)

        // .timeRuler 正常两锚不同根 → 提交后两端价位等高（anchor1.price == anchor0.price）
        e.drawingSession.addAnchor(DrawingAnchor(period: p, candleIndex: 12, price: 14), panel: .upper)
        e.drawingSession.addAnchor(DrawingAnchor(period: p, candleIndex: 20, price: 18), panel: .upper)
        DrawingEditRouter.commitPendingAndSelect(panel: .upper, mapper: m, engine: e)
        #expect(e.drawings.count == 1)
        #expect(e.drawings[0].anchors[0].price == 14)
        #expect(e.drawings[0].anchors[1].price == 14)
    }

    @Test("Q16-1 & N9: .trend + .segment 提交→选中→改样式→锁定下禁删→解锁→删除 5步端到端")
    func q16_and_n9_trendSegmentEndToEndLifecycle() {
        let e = engineInDraw(tool: .trend)
        var s = DrawingDefaultStyle()
        s.lineSubType = .segment
        s.colorToken = .cyan
        e.drawingSession.setDefaultStyle(s)

        let p = e.upperPanel.period
        let a0 = DrawingAnchor(period: p, candleIndex: 10, price: 12)
        let a1 = DrawingAnchor(period: p, candleIndex: 30, price: 18)
        e.drawingSession.addAnchor(a0, panel: .upper)
        #expect(e.drawings.isEmpty)
        e.drawingSession.addAnchor(a1, panel: .upper)
        DrawingEditRouter.commitPendingAndSelect(panel: .upper, mapper: mapper(), engine: e)

        #expect(e.drawings.count == 1)
        #expect(e.drawings[0].toolType == .trend)
        #expect(e.drawings[0].lineSubType == .segment)
        #expect(e.drawingSession.selectedDrawingID == e.drawings[0].id)

        // 切 .select 选中改样式、加/解锁、删除（N9）
        e.drawingSession.setMode(.select)
        e.drawingSession.setSelection(id: e.drawings[0].id, panel: .upper)
        var next = DrawingDefaultStyle()
        next.lineSubType = .ray
        next.thickness = 4
        next.colorToken = .purple
        #expect(DrawingEditRouter.applyStyle(next, engine: e) == true)
        #expect(e.drawings[0].lineSubType == .ray)
        #expect(e.drawings[0].thickness == 4)
        #expect(e.drawings[0].colorToken == .purple)

        #expect(DrawingEditRouter.lockButtonEnabled(engine: e) == true)
        #expect(DrawingEditRouter.toggleLockSelected(engine: e) == true)
        #expect(e.drawings[0].locked == true)
        #expect(DrawingEditRouter.deleteSelected(engine: e) == false)   // 锁定时禁删
        #expect(e.drawings.count == 1)

        #expect(DrawingEditRouter.toggleLockSelected(engine: e) == true)
        #expect(e.drawings[0].locked == false)
        #expect(DrawingEditRouter.deleteSelected(engine: e) == true)    // 解锁后可删
        #expect(e.drawings.isEmpty)
    }

    @Test("N4 & N4b: 多周期切周期丢 pending 保工具；人造混周期 commitPending 拒交保工具")
    func n4_periodChangeDiscardsPendingAndMixedPeriodFailsClosed() {
        let (e, _) = TrainingEngineInteractionTests.engineMultiPeriod()
        e.toggleDrawingMode()
        DrawingEditRouter.selectOrToggleTool(.trend, engine: e)
        e.drawingSession.addAnchor(DrawingAnchor(period: e.upperPanel.period, candleIndex: 0, price: 10), panel: .upper)
        #expect(e.upperPanel.period == .m60)
        #expect(e.drawingSession.pendingAnchors.count == 1)

        e.switchPeriodCombo(direction: .toSmaller)
        #expect(e.upperPanel.period == .m15)
        #expect(e.drawingSession.pendingAnchors.isEmpty)
        #expect(e.drawings.isEmpty)
        #expect(e.drawingSession.drawingModeActive == true)
        #expect(e.drawingSession.activeDrawingTool == .trend)

        // N4b：人造混周期提交直接拒交、只丢 pending、保工具与画线态
        e.drawingSession.addAnchor(DrawingAnchor(period: .m3, candleIndex: 0, price: 10), panel: .upper)
        e.drawingSession.addAnchor(DrawingAnchor(period: .m60, candleIndex: 1, price: 11), panel: .upper)
        #expect(e.drawingSession.commitPending(panelPosition: 0) == nil)
        #expect(e.drawingSession.pendingAnchors.isEmpty)
        #expect(e.drawingSession.drawingModeActive == true)
        #expect(e.drawingSession.activeDrawingTool == .trend)

        // 对照：同周期提交非 nil
        e.drawingSession.addAnchor(DrawingAnchor(period: .m3, candleIndex: 0, price: 10), panel: .upper)
        e.drawingSession.addAnchor(DrawingAnchor(period: .m3, candleIndex: 1, price: 11), panel: .upper)
        #expect(e.drawingSession.commitPending(panelPosition: 0) != nil)
    }

    @Test("N5 & T-UI: 换工具丢 pending；点亮工具再点入 .select；切工具保留深度 1 撤销栈；未实现 no-op")
    func n5_and_tui_selectOrToggleToolSemantics() {
        let e = engineInDraw(tool: .horizontal)
        // 先画一条水平线进入深度 1 撤销栈
        e.drawingSession.addAnchor(DrawingAnchor(period: e.upperPanel.period, candleIndex: 10, price: 15), panel: .upper)
        DrawingEditRouter.commitPendingAndSelect(panel: .upper, mapper: mapper(), engine: e)
        #expect(e.canUndoDrawing == true)

        // 切 .trend → 落 1 锚 → 再切回 .horizontal（N5）→ 丢 pending、保画线态、保撤销栈（D103）
        DrawingEditRouter.selectOrToggleTool(.trend, engine: e)
        #expect(e.drawingSession.activeDrawingTool == .trend)
        #expect(e.drawingSession.mode == .draw)
        e.drawingSession.addAnchor(DrawingAnchor(period: e.upperPanel.period, candleIndex: 15, price: 14), panel: .upper)
        #expect(e.drawingSession.pendingAnchors.count == 1)

        DrawingEditRouter.selectOrToggleTool(.horizontal, engine: e)
        #expect(e.drawingSession.pendingAnchors.isEmpty)
        #expect(e.drawingSession.activeDrawingTool == .horizontal)
        #expect(e.drawingSession.mode == .draw)
        #expect(e.drawingSession.drawingModeActive == true)
        #expect(e.canUndoDrawing == true)

        // 再点已点亮的 .horizontal → 进入 .select（保 activeDrawingTool）
        DrawingEditRouter.selectOrToggleTool(.horizontal, engine: e)
        #expect(e.drawingSession.mode == .select)
        #expect(e.drawingSession.activeDrawingTool == .horizontal)

        // 选择态点未亮 .trend → 回 .draw + 切到 .trend
        DrawingEditRouter.selectOrToggleTool(.trend, engine: e)
        #expect(e.drawingSession.mode == .draw)
        #expect(e.drawingSession.activeDrawingTool == .trend)

        // 未实现工具 .ray → no-op
        DrawingEditRouter.selectOrToggleTool(.ray, engine: e)
        #expect(e.drawingSession.activeDrawingTool == .trend)
        #expect(e.drawingSession.mode == .draw)
        #expect(e.canUndoDrawing == true)
        #expect(DrawingEditRouter.undo(engine: e) == true)
    }

    @Test("N8: applyPanelStyleMutation 真实修改趋势线（含 .segment / 颜色 / 粗细 / 线样式）")
    func n8_applyPanelStyleMutationUpdatesTrendDrawing() {
        let e = engineInDraw(tool: .trend)
        let p = e.upperPanel.period
        e.drawingSession.addAnchor(DrawingAnchor(period: p, candleIndex: 10, price: 13), panel: .upper)
        e.drawingSession.addAnchor(DrawingAnchor(period: p, candleIndex: 30, price: 17), panel: .upper)
        DrawingEditRouter.commitPendingAndSelect(panel: .upper, mapper: mapper(), engine: e)
        #expect(e.drawings.count == 1)

        DrawingEditRouter.applyPanelStyleMutation({
            $0.lineSubType = .segment
            $0.lineStyle = .dash3
            $0.thickness = 5
            $0.colorToken = .green
        }, engine: e)

        #expect(e.drawings[0].lineSubType == .segment)
        #expect(e.drawings[0].lineStyle == .dash3)
        #expect(e.drawings[0].thickness == 5)
        #expect(e.drawings[0].colorToken == .green)
        // 选择态选中线与画线态 panelToolType 检验
        #expect(DrawingEditRouter.panelToolType(engine: e) == .trend)
        e.drawingSession.setMode(.select)
        e.drawingSession.setSelection(id: e.drawings[0].id, panel: .upper)
        #expect(DrawingEditRouter.panelToolType(engine: e) == .trend)
    }

    @Test("Q18-1..6, 8, 9 + D174-3A: 同工具投影保全规范值、跨工具各自独立记忆上次设置、撤销隔离恢复、无标注工具不抹除 .right")
    func q18_projectionAndCanonicalPreservationSuite() {
        let e = engineInDraw(tool: .trend)
        let p = e.upperPanel.period
        // ① 趋势线下设 .segment + .right 规范值
        var canonical = DrawingDefaultStyle()
        canonical.lineSubType = .segment
        canonical.labelMode = .right
        canonical.thickness = 3
        e.drawingSession.setDefaultStyle(canonical)

        // ⑤ 趋势线自己下 2 锚直接落出 .segment
        e.drawingSession.addAnchor(DrawingAnchor(period: p, candleIndex: 5, price: 12), panel: .upper)
        e.drawingSession.addAnchor(DrawingAnchor(period: p, candleIndex: 20, price: 16), panel: .upper)
        DrawingEditRouter.commitPendingAndSelect(panel: .upper, mapper: mapper(), engine: e)
        #expect(e.drawings.last?.lineSubType == .segment)

        // D174 3A：切到尚未修改过的 .horizontal 继承 fallbackDefaultStyle（.straight），不污染 .trend 记忆的 .segment
        DrawingEditRouter.selectOrToggleTool(.horizontal, engine: e)
        #expect(DrawingEditRouter.panelStyle(engine: e).lineSubType == .straight)
        e.drawingSession.addAnchor(DrawingAnchor(period: p, candleIndex: 25, price: 14), panel: .upper)
        DrawingEditRouter.commitPendingAndSelect(panel: .upper, mapper: mapper(), engine: e)
        #expect(e.drawings.last?.toolType == .horizontal)
        #expect(e.drawings.last?.lineSubType == .straight)

        // 切回 .trend → 面板回显立刻恢复高亮 .segment + .right + thickness 3
        DrawingEditRouter.selectOrToggleTool(.trend, engine: e)
        #expect(DrawingEditRouter.panelStyle(engine: e).lineSubType == .segment)
        #expect(e.drawingSession.defaultStyle.lineSubType == .segment)
        #expect(e.drawingSession.defaultStyle.labelMode == .right)

        // ② 模拟 resume 后未激活具体工具的 fallbackDefaultStyle 含 .segment，进未访问工具第 1 下经投影直接可用
        let fresh = TrainingEngine.preview()
        fresh.recordRenderBounds(CGRect(x: 0, y: 0, width: 800, height: 400), panel: .upper)
        fresh.recordRenderBounds(CGRect(x: 0, y: 0, width: 800, height: 400), panel: .lower)
        fresh.drawingSession.setDefaultStyle(canonical)
        DrawingEditRouter.selectOrToggleTool(.horizontal, engine: fresh)
        #expect(DrawingEditRouter.panelStyle(engine: fresh).lineSubType == .straight)
        fresh.drawingSession.addAnchor(DrawingAnchor(period: fresh.upperPanel.period, candleIndex: 3, price: 10), panel: .upper)
        DrawingEditRouter.commitPendingAndSelect(panel: .upper, mapper: mapper(), engine: fresh)
        #expect(fresh.drawings.last?.toolType == .horizontal)
        #expect(fresh.drawings.last?.lineSubType == .straight)
        #expect(fresh.drawingSession.defaultStyle.lineSubType == .segment)

        // ③ ④ ⑧ 在当前工具下改样式并撤销/重做后 defaultStyle 规范值保持，且不影响已记忆的另一工具
        #expect(DrawingEditRouter.undo(engine: e) == true)
        #expect(e.drawingSession.defaultStyle.lineSubType == .segment)
        #expect(e.drawingSession.defaultStyle.labelMode == .right)
        #expect(DrawingEditRouter.redo(engine: e) == true)
        #expect(e.drawingSession.defaultStyle.lineSubType == .segment)

        // ⑨ hasAnyEnabledLabelMode(.trend) == false 保护：在趋势线下按面板规则改线型，不把 .right 抹成 .hidden
        DrawingEditRouter.selectOrToggleTool(.trend, engine: e)
        DrawingEditRouter.applyPanelStyleMutation({ picked in
            picked.lineSubType = .ray
            if DrawingStyleAvailability.hasAnyEnabledLabelMode(for: .trend) {
                picked.labelMode = DrawingStyleAvailability.normalizedLabelMode(
                    current: picked.labelMode, lineSubType: .ray, toolType: .trend
                )
            }
        }, engine: e)
        #expect(e.drawingSession.defaultStyle.labelMode == .right)
        DrawingEditRouter.selectOrToggleTool(.horizontal, engine: e)
        DrawingEditRouter.selectOrToggleTool(.trend, engine: e)
        #expect(e.drawingSession.defaultStyle.labelMode == .right)
        #expect(e.drawingSession.defaultStyle.lineSubType == .ray)
    }

    @Test("Q24-1 & T-Drag: 1锚出屏+1锚在屏拖动节点1只改anchors[1]；两节点各自入栈；重合拖动fail-closed")
    func q24_and_tDrag_trendNodeDragging() throws {
        let e = engineInDraw(tool: .trend)
        let p = e.upperPanel.period
        let m = mapper()
        let offscreenA0 = DrawingAnchor(period: p, candleIndex: -20, price: 12)
        let onscreenA1 = DrawingAnchor(period: p, candleIndex: 25, price: 16)
        let trend = DrawingObject(
            id: "T-Q24", toolType: .trend, anchors: [offscreenA0, onscreenA1],
            isExtended: false, panelPosition: 0, revealTick: 0, period: p, lineSubType: .segment
        )
        #expect(e.appendDrawing(trend) == true)
        e.drawingSession.setMode(.select)
        e.drawingSession.setSelection(id: trend.id, panel: .upper)

        // Q24-1：在屏节点 1 命中返原下标 1，拖动后仅 anchors[1] 变化，anchors[0] 原样不动
        let tool = TrendLineTool()
        let hitPt = CGPoint(x: m.indexToX(onscreenA1.candleIndex), y: m.priceToY(onscreenA1.price))
        #expect(DrawingNodeGeometry.hitTestNode(
            point: hitPt, drawing: trend, mapper: m,
            isVisible: tool.isVisible(drawing: trend, mapper: m), maxAnchors: 2) == 1)

        let dragged1 = try #require(DrawingNodeDrag.draggedAnchor(
            drawing: trend, anchorIndex: 1, translation: CGPoint(x: 30, y: -36), mapper: m, tool: tool))
        #expect(e.updateDrawingAnchor(id: trend.id, anchorIndex: 1, anchor: dragged1) == true)
        #expect(e.drawings[0].anchors[0] == offscreenA0)
        #expect(e.drawings[0].anchors[1] == dragged1)
        #expect(e.canUndoDrawing == true)

        // 两锚都在屏时分别拖节点 0 与节点 1 各自入栈；若拖到两锚重合则 producesRealNode == false
        let onscreenTrend = DrawingObject(
            id: "T-BOTH", toolType: .trend,
            anchors: [DrawingAnchor(period: p, candleIndex: 10, price: 14),
                      DrawingAnchor(period: p, candleIndex: 20, price: 16)],
            isExtended: false, panelPosition: 0, revealTick: 0, period: p, lineSubType: .segment
        )
        #expect(e.appendDrawing(onscreenTrend) == true)
        let moved0 = try #require(DrawingNodeDrag.draggedAnchor(
            drawing: onscreenTrend, anchorIndex: 0, translation: CGPoint(x: 20, y: 0), mapper: m, tool: tool))
        #expect(e.updateDrawingAnchor(id: onscreenTrend.id, anchorIndex: 0, anchor: moved0) == true)
        #expect(e.drawings.first { $0.id == "T-BOTH" }?.anchors[0] == moved0)
        #expect(e.drawings.first { $0.id == "T-BOTH" }?.anchors[1] == onscreenTrend.anchors[1])
        #expect(DrawingNodeDrag.producesRealNode(
            anchor: onscreenTrend.anchors[1], in: onscreenTrend, anchorIndex: 0, mapper: m, tool: tool) == false)
    }
}
