import Testing
import CoreGraphics
@testable import KlineTrainerContracts

@MainActor
@Suite("P1c-5：ChannelTool 与 RectTool 编辑路由、N1/N2/N8/N9、Q14/Q21 与节点拖动")
struct ChannelRectEditRouterTests {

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

    private func engineInDraw(tool: DrawingToolType) -> TrainingEngine {
        let e = TrainingEngine.preview()
        e.beginDrawingSession(tool: tool)
        e.drawingSession.setViewportMapper(mapper(), panel: .upper)
        return e
    }

    @Test("P1c-5-N1 & N2: 通道线 1/2 锚不成形且只显节点+主线，第 3 锚成形提交并自动选中")
    func n1_and_n2_channelThreeAnchorLifecycle() throws {
        let e = engineInDraw(tool: .channel)
        let m = mapper()
        let p = e.upperPanel.period
        let ctrl = DefaultDrawingInputController()

        let a0 = DrawingAnchor(period: p, candleIndex: 10, price: 12)
        let a1 = DrawingAnchor(period: p, candleIndex: 40, price: 16)
        let a2 = DrawingAnchor(period: p, candleIndex: 25, price: 18)

        // 第 1 锚：1 个实心节点 + 0 条线段 + 未提交 + 未选中
        e.drawingSession.addAnchor(a0, panel: .upper)
        #expect(ctrl.shouldCommit(current: e.drawingSession.pendingAnchors, tool: .channel) == false)
        let el1 = DrawingPendingGeometry.elements(anchors: e.drawingSession.pendingAnchors, mapper: m)
        #expect(el1.marks.count == 1)
        #expect(el1.segments.isEmpty)
        #expect(e.drawings.isEmpty)
        #expect(e.drawingSession.selectedDrawingID == nil)

        // 第 2 锚：2 个实心节点 + 1 条主线 + 仍未提交 + 无平行线与填充带
        e.drawingSession.addAnchor(a1, panel: .upper)
        #expect(ctrl.shouldCommit(current: e.drawingSession.pendingAnchors, tool: .channel) == false)
        let el2 = DrawingPendingGeometry.elements(anchors: e.drawingSession.pendingAnchors, mapper: m)
        #expect(el2.marks.count == 2)
        #expect(el2.segments.count == 1)
        #expect(e.drawings.isEmpty)
        #expect(e.drawingSession.selectedDrawingID == nil)

        // 第 3 锚：提交成形并自动选中，平行线与填充带均存在
        e.drawingSession.addAnchor(a2, panel: .upper)
        #expect(ctrl.shouldCommit(current: e.drawingSession.pendingAnchors, tool: .channel) == true)
        DrawingEditRouter.commitPendingAndSelect(panel: .upper, mapper: m, engine: e)
        #expect(e.drawings.count == 1)
        let created = try #require(e.drawings.first)
        #expect(created.toolType == .channel)
        #expect(created.anchors == [a0, a1, a2])
        #expect(e.drawingSession.pendingAnchors.isEmpty)
        #expect(e.drawingSession.selectedDrawingID == created.id)

        let geom = try #require(ChannelTool.visibleGeometry(for: created, mapper: m))
        #expect(geom.mainLine != nil && geom.parallelLine != nil)
        #expect(geom.fillPolygon.count >= 3)
    }

    @Test("P1c-5-N8 (第 2 组): 同周期不变量 —— 通道线 1/2 锚与箱体 1 锚切周期均丢 pending 且不改工具")
    func n8_samePeriodInvariantForChannelAndRect() {
        // 通道线 1 锚切周期
        do {
            let (e, _) = TrainingEngineInteractionTests.engineMultiPeriod()
            e.toggleDrawingMode()
            DrawingEditRouter.selectOrToggleTool(.channel, engine: e)
            e.drawingSession.addAnchor(DrawingAnchor(period: e.upperPanel.period, candleIndex: 0, price: 10), panel: .upper)
            #expect(e.upperPanel.period == .m60)
            #expect(e.drawingSession.pendingAnchors.count == 1)

            e.switchPeriodCombo(direction: .toSmaller)
            #expect(e.upperPanel.period == .m15)
            #expect(e.drawingSession.pendingAnchors.isEmpty)
            #expect(e.drawings.isEmpty)
            #expect(e.drawingSession.drawingModeActive == true)
            #expect(e.drawingSession.activeDrawingTool == .channel)
        }

        // 通道线 2 锚切周期
        do {
            let (e, _) = TrainingEngineInteractionTests.engineMultiPeriod()
            e.toggleDrawingMode()
            DrawingEditRouter.selectOrToggleTool(.channel, engine: e)
            e.drawingSession.addAnchor(DrawingAnchor(period: e.upperPanel.period, candleIndex: 0, price: 10), panel: .upper)
            e.drawingSession.addAnchor(DrawingAnchor(period: e.upperPanel.period, candleIndex: 1, price: 11), panel: .upper)
            #expect(e.drawingSession.pendingAnchors.count == 2)

            e.switchPeriodCombo(direction: .toSmaller)
            #expect(e.upperPanel.period == .m15)
            #expect(e.drawingSession.pendingAnchors.isEmpty)
            #expect(e.drawings.isEmpty)
            #expect(e.drawingSession.drawingModeActive == true)
            #expect(e.drawingSession.activeDrawingTool == .channel)
        }

        // 箱体 1 锚切周期
        do {
            let (e, _) = TrainingEngineInteractionTests.engineMultiPeriod()
            e.toggleDrawingMode()
            DrawingEditRouter.selectOrToggleTool(.rect, engine: e)
            e.drawingSession.addAnchor(DrawingAnchor(period: e.upperPanel.period, candleIndex: 0, price: 10), panel: .upper)
            #expect(e.drawingSession.pendingAnchors.count == 1)

            e.switchPeriodCombo(direction: .toSmaller)
            #expect(e.upperPanel.period == .m15)
            #expect(e.drawingSession.pendingAnchors.isEmpty)
            #expect(e.drawings.isEmpty)
            #expect(e.drawingSession.drawingModeActive == true)
            #expect(e.drawingSession.activeDrawingTool == .rect)
        }
    }

    @Test("P1c-5-N9 & Q14 双半：箱体在任意 lineSubType 正常落线/编辑/锁定/删除，且面板线型全灰并保全规范默认")
    func n9_and_q14_rectCommitsUnderAllSubtypesWhileUiIsAllDisabled() throws {
        let e = engineInDraw(tool: .rect)
        let m = mapper()
        let p = e.upperPanel.period

        // 半边 A（有效性）：.straight / .ray / .segment 全部正常落线、自动选中、可编辑、可锁可删
        for (i, sub) in LineSubType.allCases.enumerated() {
            var style = DrawingDefaultStyle()
            style.lineSubType = sub
            style.labelMode = .right
            style.thickness = 2
            e.drawingSession.setDefaultStyle(style)

            let a0 = DrawingAnchor(period: p, candleIndex: 10 + i * 5, price: 12)
            let a1 = DrawingAnchor(period: p, candleIndex: 25 + i * 5, price: 17)
            e.drawingSession.addAnchor(a0, panel: .upper)
            e.drawingSession.addAnchor(a1, panel: .upper)
            DrawingEditRouter.commitPendingAndSelect(panel: .upper, mapper: m, engine: e)
            #expect(e.drawings.count == i + 1, "箱体在 \(sub) 下必须正常落线")
            #expect(e.drawingSession.selectedDrawingID == e.drawings.last?.id)
        }

        // 选中最后一条箱体 → 修改颜色/粗细/线样式、锁定拒删、解锁删除
        let targetID = try #require(e.drawings.last?.id)
        e.drawingSession.setMode(.select)
        e.drawingSession.setSelection(id: targetID, panel: .upper)
        #expect(DrawingEditRouter.panelToolType(engine: e) == .rect)
        DrawingEditRouter.applyPanelStyleMutation({
            $0.colorToken = .blue
            $0.thickness = 4
            $0.lineStyle = .dash2
        }, engine: e)
        let edited = try #require(e.drawings.last)
        #expect(edited.colorToken == .blue && edited.thickness == 4 && edited.lineStyle == .dash2)
        #expect(edited.labelMode == .hidden)

        #expect(DrawingEditRouter.toggleLockSelected(engine: e) == true)
        #expect(DrawingEditRouter.deleteSelected(engine: e) == false)
        #expect(DrawingEditRouter.toggleLockSelected(engine: e) == true)
        #expect(DrawingEditRouter.deleteSelected(engine: e) == true)
        #expect(e.drawings.count == 2)

        // 半边 B（UI 灰态 & 规范默认保全）：箱体下线型/标注全灰，在箱体下改颜色不抹掉 canonical (.segment, .right)
        for sub in LineSubType.allCases {
            #expect(DrawingStyleAvailability.isRenderableSubType(sub, toolType: .rect) == true)
            #expect(DrawingStyleAvailability.uiLineSubTypeEnabled(sub, toolType: .rect) == false)
            for mode in LabelMode.allCases {
                #expect(DrawingStyleAvailability.uiLabelModeEnabled(mode, lineSubType: sub, toolType: .rect) == false)
            }
        }
        #expect(DrawingStyleAvailability.hasAnyEnabledLabelMode(for: .rect) == false)

        DrawingEditRouter.selectOrToggleTool(.rect, engine: e)
        var canonical = DrawingDefaultStyle()
        canonical.lineSubType = .segment
        canonical.labelMode = .right
        e.drawingSession.setDefaultStyle(canonical)
        DrawingEditRouter.applyPanelStyleMutation({ $0.colorToken = .purple }, engine: e)
        #expect(e.drawingSession.defaultStyle.lineSubType == .segment)
        #expect(e.drawingSession.defaultStyle.labelMode == .right)
        // 切走再切回 .rect：箱体自己的规范 .segment + .right + .purple 完整记忆保留
        DrawingEditRouter.selectOrToggleTool(.trend, engine: e)
        DrawingEditRouter.selectOrToggleTool(.rect, engine: e)
        #expect(e.drawingSession.defaultStyle.lineSubType == .segment)
        #expect(e.drawingSession.defaultStyle.labelMode == .right)
        #expect(e.drawingSession.defaultStyle.colorToken == .purple)
    }

    @Test("Q21 & T-Drag（通道线）：3 锚节点投影、近邻命中与各自拖动（含 p3 跨主线翻转）")
    func q21_and_nodeDrag_channelThreeNodes() throws {
        let e = engineInDraw(tool: .channel)
        let m = mapper()
        let p = e.upperPanel.period
        let tool = ChannelTool()

        let a0 = DrawingAnchor(period: p, candleIndex: 10, price: 12)
        let a1 = DrawingAnchor(period: p, candleIndex: 40, price: 16)
        let a2 = DrawingAnchor(period: p, candleIndex: 25, price: 18)
        let ch = DrawingObject(id: "CH-DRAG", toolType: .channel, anchors: [a0, a1, a2],
                               isExtended: false, panelPosition: 0, revealTick: 0, period: p, lineSubType: .segment)
        #expect(e.appendDrawing(ch) == true)

        // Q21 节点投影对齐
        let marks = DrawingNodeGeometry.marks(for: ch, mapper: m, isVisible: true, maxAnchors: 3)
        #expect(marks.count == 3)
        #expect(marks[0] == .real(index: 0, at: CGPoint(x: m.indexToX(10), y: m.priceToY(12))))
        #expect(marks[1] == .real(index: 1, at: CGPoint(x: m.indexToX(40), y: m.priceToY(16))))
        #expect(marks[2] == .real(index: 2, at: CGPoint(x: m.indexToX(25), y: m.priceToY(18))))

        // Q21 近邻两节点命中歧义（节点 0 与 2 相距 4pt，均 ≤ 11pt）
        let dy4 = Double(4.0) * 10.0 / 360.0
        let closeCh = DrawingObject(
            id: "CH-CLOSE", toolType: .channel,
            anchors: [
                DrawingAnchor(period: p, candleIndex: 10, price: 15.0),
                DrawingAnchor(period: p, candleIndex: 30, price: 17.0),
                DrawingAnchor(period: p, candleIndex: 10, price: 15.0 - dy4),
            ],
            isExtended: false, panelPosition: 0, period: p, lineSubType: .segment
        )
        let p0 = CGPoint(x: m.indexToX(10), y: m.priceToY(15.0))
        let p2 = CGPoint(x: m.indexToX(10), y: m.priceToY(15.0 - dy4))
        #expect(DrawingNodeGeometry.hitTestNode(point: CGPoint(x: p0.x, y: p0.y - 1), drawing: closeCh, mapper: m, isVisible: true, maxAnchors: 3) == 0)
        #expect(DrawingNodeGeometry.hitTestNode(point: CGPoint(x: p2.x, y: p2.y + 1), drawing: closeCh, mapper: m, isVisible: true, maxAnchors: 3) == 2)
        #expect(DrawingNodeGeometry.hitTestNode(point: CGPoint(x: p0.x, y: (p0.y + p2.y) / 2), drawing: closeCh, mapper: m, isVisible: true, maxAnchors: 3) == 0)

        // 逐个拖动 0 / 1 / 2 三个节点，其余两锚原样不变，且 p3 拖到主线另一侧仍可见
        for idx in 0..<3 {
            let current = try #require(e.drawings.first { $0.id == "CH-DRAG" })
            let delta = idx == 2 ? CGPoint(x: 0, y: 216) : CGPoint(x: 20, y: -18)
            let moved = try #require(DrawingNodeDrag.draggedAnchor(drawing: current, anchorIndex: idx, translation: delta, mapper: m, tool: tool))
            #expect(e.updateDrawingAnchor(id: "CH-DRAG", anchorIndex: idx, anchor: moved) == true)
            let updated = try #require(e.drawings.first { $0.id == "CH-DRAG" })
            #expect(updated.anchors[idx] == moved)
            for other in 0..<3 where other != idx {
                #expect(updated.anchors[other] == current.anchors[other])
            }
            #expect(e.canUndoDrawing == true)
        }

        // 拖动节点 0 与节点 1 重合 → fail-closed
        let latest = try #require(e.drawings.first { $0.id == "CH-DRAG" })
        #expect(DrawingNodeDrag.producesRealNode(anchor: latest.anchors[1], in: latest, anchorIndex: 0, mapper: m, tool: tool) == false)
    }

    @Test("Q21 & T-Drag（箱体）：2 对角节点投影、近邻命中与拖动（含零宽/零高退化 fail-closed）")
    func q21_and_nodeDrag_rectTwoDiagonalNodes() throws {
        let e = engineInDraw(tool: .rect)
        let m = mapper()
        let p = e.upperPanel.period
        let tool = RectTool()

        let a0 = DrawingAnchor(period: p, candleIndex: 15, price: 13)
        let a1 = DrawingAnchor(period: p, candleIndex: 45, price: 17)
        let rect = DrawingObject(id: "R-DRAG", toolType: .rect, anchors: [a0, a1],
                                 isExtended: false, panelPosition: 0, revealTick: 0, period: p)
        #expect(e.appendDrawing(rect) == true)

        let marks = DrawingNodeGeometry.marks(for: rect, mapper: m, isVisible: true, maxAnchors: 2)
        #expect(marks.count == 2)
        #expect(marks[0] == .real(index: 0, at: CGPoint(x: m.indexToX(15), y: m.priceToY(13))))
        #expect(marks[1] == .real(index: 1, at: CGPoint(x: m.indexToX(45), y: m.priceToY(17))))

        // 近邻 2 节点命中（对角距 ≤ 11pt）
        let dy4 = Double(4.0) * 10.0 / 360.0
        let smallRect = DrawingObject(
            id: "R-CLOSE", toolType: .rect,
            anchors: [
                DrawingAnchor(period: p, candleIndex: 10, price: 15.0),
                DrawingAnchor(period: p, candleIndex: 11, price: 15.0 - dy4),
            ],
            isExtended: false, panelPosition: 0, period: p
        )
        let r0 = CGPoint(x: m.indexToX(10), y: m.priceToY(15.0))
        let r1 = CGPoint(x: m.indexToX(11), y: m.priceToY(15.0 - dy4))
        #expect(DrawingNodeGeometry.hitTestNode(point: r0, drawing: smallRect, mapper: m, isVisible: true, maxAnchors: 2) == 0)
        #expect(DrawingNodeGeometry.hitTestNode(point: r1, drawing: smallRect, mapper: m, isVisible: true, maxAnchors: 2) == 1)

        // 拖节点 0 与节点 1（包括将节点 0 拖过节点 1 的对角翻转）
        let moved0 = try #require(DrawingNodeDrag.draggedAnchor(
            drawing: rect, anchorIndex: 0, translation: CGPoint(x: 400, y: -200), mapper: m, tool: tool))
        #expect(e.updateDrawingAnchor(id: "R-DRAG", anchorIndex: 0, anchor: moved0) == true)
        let after0 = try #require(e.drawings.first { $0.id == "R-DRAG" })
        #expect(after0.anchors[0] == moved0 && after0.anchors[1] == a1)

        let moved1 = try #require(DrawingNodeDrag.draggedAnchor(
            drawing: after0, anchorIndex: 1, translation: CGPoint(x: -50, y: 36), mapper: m, tool: tool))
        #expect(e.updateDrawingAnchor(id: "R-DRAG", anchorIndex: 1, anchor: moved1) == true)
        let after1 = try #require(e.drawings.first { $0.id == "R-DRAG" })
        #expect(after1.anchors[0] == moved0 && after1.anchors[1] == moved1)
        #expect(e.canUndoDrawing == true)

        // 拖到零宽（同 candleIndex）或零高（同 price）→ producesRealNode == false
        let zeroWidth = DrawingAnchor(period: p, candleIndex: after1.anchors[1].candleIndex, price: after1.anchors[0].price)
        let zeroHeight = DrawingAnchor(period: p, candleIndex: after1.anchors[0].candleIndex, price: after1.anchors[1].price)
        #expect(DrawingNodeDrag.producesRealNode(anchor: zeroWidth, in: after1, anchorIndex: 0, mapper: m, tool: tool) == false)
        #expect(DrawingNodeDrag.producesRealNode(anchor: zeroHeight, in: after1, anchorIndex: 0, mapper: m, tool: tool) == false)
    }
}
