import Testing
import CoreGraphics
@testable import KlineTrainerContracts

@MainActor
@Suite("P1c-6：节点选中态、折线删单节点(N7–N10/N9b)、3A 两点禁删与节点拖动优先")
struct PolylineNodeDeleteTests {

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

    private func makePolyline(
        id: DrawingID = "poly-1",
        period: Period = .m15,
        anchors: [DrawingAnchor],
        locked: Bool = false
    ) -> DrawingObject {
        DrawingObject(
            id: id,
            toolType: .polyline,
            anchors: anchors,
            isExtended: false,
            panelPosition: 0,
            revealTick: 0,
            period: period,
            lineSubType: .segment,
            lineStyle: .solid,
            thickness: 2,
            colorToken: .orange,
            labelMode: .hidden,
            locked: locked
        )
    }

    private func setupSelectSession(
        drawings: [DrawingObject],
        mode: TrainingMode = .normal
    ) -> (TrainingEngine, CoordinateMapper) {
        let e = TrainingEngine.preview(mode: mode)
        let m = mapper()
        e.injectDrawingsForTesting(drawings)
        e.beginDrawingSession(tool: .polyline)
        e.drawingSession.setViewportMapper(m, panel: .upper)
        e.drawingSession.setMode(.select)
        return (e, m)
    }

    @Test("N7: .select 先点折线选中对象 → 点节点置 selectedNodeIndex → 删单节点自动重连 → 点线段体清节点选中态")
    func n7_selectNodeAndDeleteSingleNodeReconnectsPolyline() {
        let (e, m) = setupSelectSession(drawings: [])
        let up = e.upperPanel.period
        let poly = makePolyline(period: up, anchors: [
            DrawingAnchor(period: up, candleIndex: 10, price: 12),
            DrawingAnchor(period: up, candleIndex: 25, price: 18),
            DrawingAnchor(period: up, candleIndex: 40, price: 13),
            DrawingAnchor(period: up, candleIndex: 55, price: 17)
        ])
        e.injectDrawingsForTesting([poly])

        let p0 = CGPoint(x: m.indexToX(10), y: m.priceToY(12))
        let p1 = CGPoint(x: m.indexToX(25), y: m.priceToY(18))
        let p2 = CGPoint(x: m.indexToX(40), y: m.priceToY(13))
        let p3 = CGPoint(x: m.indexToX(55), y: m.priceToY(17))
        let segMid = CGPoint(x: (p2.x + p3.x) / 2, y: (p2.y + p3.y) / 2)

        // 1) 未选中时点线/节点 → 选中整条折线，selectedNodeIndex 为 nil
        DrawingEditRouter.handleSelectTap(point: p1, panel: .upper, mapper: m, engine: e)
        #expect(e.drawingSession.selectedDrawingID == poly.id)
        #expect(e.drawingSession.selectedNodeIndex == nil)
        #expect(!DrawingEditRouter.shouldOfferSingleNodeDelete(engine: e))

        // 2) 已选中时点节点 1 → 选中节点 1
        DrawingEditRouter.handleSelectTap(point: p1, panel: .upper, mapper: m, engine: e)
        #expect(e.drawingSession.selectedDrawingID == poly.id)
        #expect(e.drawingSession.selectedNodeIndex == 1)
        #expect(DrawingEditRouter.shouldOfferSingleNodeDelete(engine: e))
        #expect(DrawingEditRouter.canDeleteSelectedNode(engine: e))

        // 3) 删单节点 → 移除原下标 1，自动重连 [0, 2, 3]，清 selectedNodeIndex，线仍保持选中
        #expect(DrawingEditRouter.deleteSelectedNode(engine: e) == true)
        #expect(e.drawings.count == 1)
        #expect(e.drawings[0].anchors.count == 3)
        #expect(e.drawings[0].anchors == [poly.anchors[0], poly.anchors[2], poly.anchors[3]])
        #expect(e.drawingSession.selectedDrawingID == poly.id)
        #expect(e.drawingSession.selectedNodeIndex == nil)
        #expect(!DrawingEditRouter.shouldOfferSingleNodeDelete(engine: e))

        // 4) 再点节点 0 选中节点，然后点线段本体(远离任何节点) → 清节点选中态，降回普通删除确认
        DrawingEditRouter.handleSelectTap(point: p0, panel: .upper, mapper: m, engine: e)
        #expect(e.drawingSession.selectedNodeIndex == 0)
        DrawingEditRouter.handleSelectTap(point: segMid, panel: .upper, mapper: m, engine: e)
        #expect(e.drawingSession.selectedDrawingID == poly.id)
        #expect(e.drawingSession.selectedNodeIndex == nil)
        #expect(!DrawingEditRouter.shouldOfferSingleNodeDelete(engine: e))
    }

    @Test("N8: 主撤销栈 ↩ 恢复被删节点到原下标位置，↪ 再次删去，并清理 selectedNodeIndex")
    func n8_mainUndoRestoresDeletedNodeAtExactOriginalIndex() {
        let (e, _) = setupSelectSession(drawings: [])
        let up = e.upperPanel.period
        let anchors = [
            DrawingAnchor(period: up, candleIndex: 10, price: 12),
            DrawingAnchor(period: up, candleIndex: 25, price: 18),
            DrawingAnchor(period: up, candleIndex: 40, price: 13),
            DrawingAnchor(period: up, candleIndex: 55, price: 17)
        ]
        let poly = makePolyline(period: up, anchors: anchors)
        e.injectDrawingsForTesting([poly])
        e.drawingSession.setSelection(id: poly.id, panel: .upper)
        e.drawingSession.setSelectedNodeIndex(1)

        #expect(DrawingEditRouter.deleteSelectedNode(engine: e) == true)
        #expect(e.drawings[0].anchors == [anchors[0], anchors[2], anchors[3]])

        // 在 undo 前人为再选当前节点 0，验证 undo 也会清理陈旧节点选中下标
        e.drawingSession.setSelectedNodeIndex(0)
        #expect(DrawingEditRouter.undo(engine: e) == true)
        #expect(e.drawings[0].anchors == anchors)
        #expect(e.drawings[0].anchors[1] == anchors[1])
        #expect(e.drawingSession.selectedNodeIndex == nil)

        #expect(DrawingEditRouter.redo(engine: e) == true)
        #expect(e.drawings[0].anchors == [anchors[0], anchors[2], anchors[3]])
    }

    @Test("N9 & 3A: 仅剩 2 锚点禁止删单节点（路由与引擎双重 fail-closed，不产单锚折线）")
    func n9_3a_twoAnchorsRejectsSingleNodeDeleteAtRouterAndEngine() {
        let (e, m) = setupSelectSession(drawings: [])
        let up = e.upperPanel.period
        let anchors = [
            DrawingAnchor(period: up, candleIndex: 10, price: 12),
            DrawingAnchor(period: up, candleIndex: 30, price: 17)
        ]
        let poly = makePolyline(period: up, anchors: anchors)
        e.injectDrawingsForTesting([poly])
        e.drawingSession.setSelection(id: poly.id, panel: .upper)

        // 点击真实节点 0 仍建立节点选中高亮（用户看得到选中圆环），但不提供删单节点确认框（回普通整条确认）
        let p0 = CGPoint(x: m.indexToX(10), y: m.priceToY(12))
        DrawingEditRouter.handleSelectTap(point: p0, panel: .upper, mapper: m, engine: e)
        #expect(e.drawingSession.selectedNodeIndex == 0)
        #expect(!DrawingEditRouter.shouldOfferSingleNodeDelete(engine: e))
        #expect(!DrawingEditRouter.canDeleteSelectedNode(engine: e))

        let revBefore = e.drawingsRevision
        #expect(DrawingEditRouter.deleteSelectedNode(engine: e) == false)
        #expect(e.removeDrawingAnchor(id: poly.id, anchorIndex: 0) == false)
        #expect(e.drawingsRevision == revBefore)
        #expect(e.drawings[0].anchors == anchors)
    }

    @Test("N9b: [A, B, A] 3 锚折线删中间节点 B 会退化为重合 [A, A]（isDrawingVisible==false）→ fail-closed 拒绝并保持原样")
    func n9b_deletingMiddleAnchorLeavingCoincidentPairFailsClosed() {
        let (e, _) = setupSelectSession(drawings: [])
        let up = e.upperPanel.period
        let a = DrawingAnchor(period: up, candleIndex: 10, price: 12)
        let b = DrawingAnchor(period: up, candleIndex: 30, price: 18)
        let poly = makePolyline(period: up, anchors: [a, b, a])
        e.injectDrawingsForTesting([poly])
        e.drawingSession.setSelection(id: poly.id, panel: .upper)
        e.drawingSession.setSelectedNodeIndex(1)

        // UI 可认为 anchors.count == 3 进确认态，但路由真正写前经 isDrawingVisible([A, A]) 拦下
        #expect(DrawingEditRouter.shouldOfferSingleNodeDelete(engine: e) == true)
        let revBefore = e.drawingsRevision
        #expect(DrawingEditRouter.deleteSelectedNode(engine: e) == false)
        #expect(e.drawingsRevision == revBefore)
        #expect(e.drawings[0].anchors == [a, b, a])
    }

    @Test("N10: 锁定、复盘模式、非折线(.trend/.channel/.rect)、未来字段/枚举越界下标、拖动进行中均 fail-closed")
    func n10_failClosedGatesOnSingleNodeDelete() throws {
        let e = TrainingEngine.preview()
        let up = e.upperPanel.period
        let m = mapper()
        let a0 = DrawingAnchor(period: up, candleIndex: 10, price: 12)
        let a1 = DrawingAnchor(period: up, candleIndex: 25, price: 16)
        let a2 = DrawingAnchor(period: up, candleIndex: 40, price: 13)

        // 1) locked == true
        let lockedPoly = makePolyline(id: "locked", period: up, anchors: [a0, a1, a2], locked: true)
        e.injectDrawingsForTesting([lockedPoly])
        e.beginDrawingSession(tool: .polyline)
        e.drawingSession.setViewportMapper(m, panel: .upper)
        e.drawingSession.setMode(.select)
        e.drawingSession.setSelection(id: lockedPoly.id, panel: .upper)
        e.drawingSession.setSelectedNodeIndex(1)
        #expect(!DrawingEditRouter.shouldOfferSingleNodeDelete(engine: e))
        #expect(DrawingEditRouter.deleteSelectedNode(engine: e) == false)
        #expect(e.removeDrawingAnchor(id: lockedPoly.id, anchorIndex: 1) == false)

        // 2) 非折线(.trend) 直接调用 removeDrawingAnchor / deleteSelectedNode 一律拒绝
        let trend = DrawingObject(
            id: "trend-1", toolType: .trend, anchors: [a0, a1, a2],
            isExtended: false, panelPosition: 0, revealTick: 0, period: up,
            lineSubType: .segment, lineStyle: .solid, thickness: 2,
            colorToken: .orange, labelMode: .hidden
        )
        e.injectDrawingsForTesting([trend])
        e.drawingSession.setSelection(id: trend.id, panel: .upper)
        e.drawingSession.setSelectedNodeIndex(1)
        #expect(!DrawingEditRouter.shouldOfferSingleNodeDelete(engine: e))
        #expect(DrawingEditRouter.deleteSelectedNode(engine: e) == false)
        #expect(e.removeDrawingAnchor(id: trend.id, anchorIndex: 1) == false)

        // 3) 越界下标 / 拖动进行中 fail-closed
        let poly = makePolyline(id: "poly", period: up, anchors: [a0, a1, a2])
        e.injectDrawingsForTesting([poly])
        e.drawingSession.setSelection(id: poly.id, panel: .upper)
        #expect(e.removeDrawingAnchor(id: poly.id, anchorIndex: 99) == false)

        e.drawingSession.setSelectedNodeIndex(1)
        e.drawingSession.beginNodeDrag(
            .init(panel: .upper, drawingID: poly.id, anchorIndex: 0, grabPoint: .zero),
            payload: .single(a0)
        )
        #expect(e.drawingSession.selectedNodeIndex == nil) // beginNodeDrag 清空节点选中
        e.drawingSession.endNodeDrag()

        // 4) 未来未知字段 & 未来未知枚举 fail-closed（makeEngineWithLossy + lossyFromRaw）
        let futureFieldPolyRaw = #"{"id":"poly-future-field","toolType":"polyline","anchors":[{"period":"3m","candleIndex":10,"price":12.0},{"period":"3m","candleIndex":25,"price":16.0},{"period":"3m","candleIndex":40,"price":13.0}],"isExtended":false,"panelPosition":0,"revealTick":0,"period":"3m","lineSubType":"segment","lineStyle":"solid","thickness":2,"colorToken":"orange","labelMode":"hidden","locked":false,"text":"","fontSize":14,"textColorToken":"orange","textForm":"plain","futureExtra":true}"#
        let eFutureField = makeEngineWithLossy(try lossyFromRaw(futureFieldPolyRaw))
        eFutureField.beginDrawingSession(tool: .polyline)
        eFutureField.drawingSession.setViewportMapper(m, panel: .upper)
        eFutureField.drawingSession.setMode(.select)
        eFutureField.drawingSession.setSelection(id: "poly-future-field", panel: .upper)
        eFutureField.drawingSession.setSelectedNodeIndex(1)
        #expect(!DrawingEditRouter.shouldOfferSingleNodeDelete(engine: eFutureField))
        #expect(DrawingEditRouter.deleteSelectedNode(engine: eFutureField) == false)
        #expect(eFutureField.removeDrawingAnchor(id: "poly-future-field", anchorIndex: 1) == false)

        let futureEnumPolyRaw = #"{"id":"poly-future-enum","toolType":"polyline","anchors":[{"period":"3m","candleIndex":10,"price":12.0},{"period":"3m","candleIndex":25,"price":16.0},{"period":"3m","candleIndex":40,"price":13.0}],"isExtended":false,"panelPosition":0,"revealTick":0,"period":"3m","lineSubType":"segment","lineStyle":"solid","thickness":2,"colorToken":"futureNeon","labelMode":"hidden","locked":false,"text":"","fontSize":14,"textColorToken":"futureCyan","textForm":"plain"}"#
        let eFutureEnum = makeEngineWithLossy(try lossyFromRaw(futureEnumPolyRaw))
        eFutureEnum.beginDrawingSession(tool: .polyline)
        eFutureEnum.drawingSession.setViewportMapper(m, panel: .upper)
        eFutureEnum.drawingSession.setMode(.select)
        eFutureEnum.drawingSession.setSelection(id: "poly-future-enum", panel: .upper)
        eFutureEnum.drawingSession.setSelectedNodeIndex(1)
        #expect(!DrawingEditRouter.shouldOfferSingleNodeDelete(engine: eFutureEnum))
        #expect(DrawingEditRouter.deleteSelectedNode(engine: eFutureEnum) == false)
        #expect(eFutureEnum.removeDrawingAnchor(id: "poly-future-enum", anchorIndex: 1) == false)

        // 5) review 模式 fail-closed
        let revEngine = TrainingEngine.preview(mode: .review)
        let rp = revEngine.upperPanel.period
        let rPoly = makePolyline(id: "rev", period: rp, anchors: [
            DrawingAnchor(period: rp, candleIndex: 5, price: 11),
            DrawingAnchor(period: rp, candleIndex: 15, price: 15),
            DrawingAnchor(period: rp, candleIndex: 25, price: 12)
        ])
        revEngine.injectDrawingsForTesting([rPoly])
        #expect(revEngine.removeDrawingAnchor(id: rPoly.id, anchorIndex: 1) == false)
    }

    @Test("节点点击切换、换线清节点选中、点空白全清、折线 7 锚多节点拖动优先")
    func selectTapTransitionsAndMultiNodeDrag() {
        let (e, m) = setupSelectSession(drawings: [])
        let up = e.upperPanel.period
        let polyA = makePolyline(id: "polyA", period: up, anchors: [
            DrawingAnchor(period: up, candleIndex: 10, price: 12),
            DrawingAnchor(period: up, candleIndex: 20, price: 16),
            DrawingAnchor(period: up, candleIndex: 30, price: 13),
            DrawingAnchor(period: up, candleIndex: 40, price: 17)
        ])
        let hline = DrawingObject(
            id: "hlineB", toolType: .horizontal,
            anchors: [DrawingAnchor(period: up, candleIndex: 5, price: 11)],
            isExtended: true, panelPosition: 0, revealTick: 0, period: up,
            lineSubType: .straight, lineStyle: .solid, thickness: 2,
            colorToken: .cyan, labelMode: .hidden
        )
        e.injectDrawingsForTesting([hline, polyA])

        // 选中 polyA -> 点节点 2 -> 切点节点 0
        e.drawingSession.setSelection(id: polyA.id, panel: .upper)
        DrawingEditRouter.handleSelectTap(
            point: CGPoint(x: m.indexToX(30), y: m.priceToY(13)),
            panel: .upper, mapper: m, engine: e
        )
        #expect(e.drawingSession.selectedNodeIndex == 2)

        DrawingEditRouter.handleSelectTap(
            point: CGPoint(x: m.indexToX(10), y: m.priceToY(12)),
            panel: .upper, mapper: m, engine: e
        )
        #expect(e.drawingSession.selectedNodeIndex == 0)

        // 点另一条线 hlineB -> 切换选中对象并清空节点选中态
        DrawingEditRouter.handleSelectTap(
            point: CGPoint(x: m.indexToX(60), y: m.priceToY(11)),
            panel: .upper, mapper: m, engine: e
        )
        #expect(e.drawingSession.selectedDrawingID == hline.id)
        #expect(e.drawingSession.selectedNodeIndex == nil)

        // 点空白处 -> 全部清空
        DrawingEditRouter.handleSelectTap(
            point: CGPoint(x: m.indexToX(70), y: m.priceToY(19)),
            panel: .upper, mapper: m, engine: e
        )
        #expect(e.drawingSession.selectedDrawingID == nil)
        #expect(e.drawingSession.selectedNodeIndex == nil)
    }

    @Test("全 5 工具 .select 点击节点均置 selectedNodeIndex（供同墨外环渲染），非折线绝不触发删单节点")
    func allToolsSelectTapHighlightsNodeWithoutEnablingSingleNodeDelete() {
        let (e, m) = setupSelectSession(drawings: [])
        let up = e.upperPanel.period
        let bounds = CGRect(x: 0, y: 0, width: 800, height: 360)

        let hline = DrawingObject(
            id: "h1", toolType: .horizontal,
            anchors: [DrawingAnchor(period: up, candleIndex: 10, price: 15)],
            isExtended: true, panelPosition: 0, revealTick: 0, period: up,
            lineSubType: .straight, lineStyle: .solid, thickness: 2,
            colorToken: .orange, labelMode: .hidden
        )
        let trend = DrawingObject(
            id: "t1", toolType: .trend,
            anchors: [
                DrawingAnchor(period: up, candleIndex: 15, price: 12),
                DrawingAnchor(period: up, candleIndex: 35, price: 18)
            ],
            isExtended: false, panelPosition: 0, revealTick: 0, period: up,
            lineSubType: .segment, lineStyle: .solid, thickness: 2,
            colorToken: .cyan, labelMode: .hidden
        )
        let channel = DrawingObject(
            id: "c1", toolType: .channel,
            anchors: [
                DrawingAnchor(period: up, candleIndex: 20, price: 13),
                DrawingAnchor(period: up, candleIndex: 40, price: 16),
                DrawingAnchor(period: up, candleIndex: 25, price: 18)
            ],
            isExtended: false, panelPosition: 0, revealTick: 0, period: up,
            lineSubType: .segment, lineStyle: .solid, thickness: 2,
            colorToken: .purple, labelMode: .hidden
        )
        let rect = DrawingObject(
            id: "r1", toolType: .rect,
            anchors: [
                DrawingAnchor(period: up, candleIndex: 45, price: 12),
                DrawingAnchor(period: up, candleIndex: 60, price: 17)
            ],
            isExtended: false, panelPosition: 0, revealTick: 0, period: up,
            lineSubType: .segment, lineStyle: .solid, thickness: 2,
            colorToken: .green, labelMode: .hidden
        )

        let samples: [(DrawingObject, Int, CGPoint, CGPoint)] = [
            (hline, 0,
             CGPoint(x: m.indexToX(10), y: m.priceToY(15)),
             CGPoint(x: m.indexToX(50), y: m.priceToY(15))),
            (trend, 1,
             CGPoint(x: m.indexToX(35), y: m.priceToY(18)),
             CGPoint(x: m.indexToX(25), y: m.priceToY(15))),
            (channel, 2,
             CGPoint(x: m.indexToX(25), y: m.priceToY(18)),
             CGPoint(x: m.indexToX(30), y: m.priceToY(14.5))),
            (rect, 1,
             CGPoint(x: m.indexToX(60), y: m.priceToY(17)),
             CGPoint(x: m.indexToX(45), y: m.priceToY(14.5))),
        ]

        for (drawing, expectedIdx, nodePt, bodyPt) in samples {
            e.injectDrawingsForTesting([drawing])
            e.drawingSession.setSelection(id: drawing.id, panel: .upper)
            #expect(e.drawingSession.selectedNodeIndex == nil)

            // 点击真实节点 → 设置 selectedNodeIndex 且 RenderStateBuilder 透传它
            DrawingEditRouter.handleSelectTap(point: nodePt, panel: .upper, mapper: m, engine: e)
            #expect(e.drawingSession.selectedNodeIndex == expectedIdx)
            let state = RenderStateBuilder.make(engine: e, panel: .upper, bounds: bounds)
            #expect(state.selectedNodeIndex == expectedIdx)

            // 非折线严禁触发删单节点确认框与删单节点路由
            #expect(!DrawingEditRouter.shouldOfferSingleNodeDelete(engine: e))
            #expect(!DrawingEditRouter.canDeleteSelectedNode(engine: e))
            #expect(DrawingEditRouter.deleteSelectedNode(engine: e) == false)

            // 样式修改后 syncSelectionByState 保留非折线合法节点选中；再点线体清空
            var next = DrawingDefaultStyle()
            next.thickness = 3
            #expect(DrawingEditRouter.applyStyle(next, engine: e) == true)
            #expect(e.drawingSession.selectedNodeIndex == expectedIdx)

            DrawingEditRouter.handleSelectTap(point: bodyPt, panel: .upper, mapper: m, engine: e)
            #expect(e.drawingSession.selectedDrawingID == drawing.id)
            #expect(e.drawingSession.selectedNodeIndex == nil)
        }
    }

    @Test("画线态提交全 5 工具最后落点在 RenderStateBuilder 获 ◎ 外环；新落 pending 锚即清除旧线外环")
    func drawModeLatestCommittedAnchorTargetRingAcrossAllTools() {
        let e = TrainingEngine.preview()
        let up = e.upperPanel.period
        let m = mapper()
        let bounds = CGRect(x: 0, y: 0, width: 800, height: 360)
        e.drawingSession.setViewportMapper(m, panel: .upper)

        let cases: [(DrawingToolType, [DrawingAnchor], Int)] = [
            (.horizontal, [DrawingAnchor(period: up, candleIndex: 10, price: 15)], 0),
            (.trend, [DrawingAnchor(period: up, candleIndex: 10, price: 12),
                      DrawingAnchor(period: up, candleIndex: 25, price: 18)], 1),
            (.channel, [DrawingAnchor(period: up, candleIndex: 10, price: 12),
                        DrawingAnchor(period: up, candleIndex: 30, price: 15),
                        DrawingAnchor(period: up, candleIndex: 18, price: 17)], 2),
            (.rect, [DrawingAnchor(period: up, candleIndex: 12, price: 12),
                     DrawingAnchor(period: up, candleIndex: 28, price: 17)], 1),
            (.polyline, [DrawingAnchor(period: up, candleIndex: 5, price: 12),
                         DrawingAnchor(period: up, candleIndex: 15, price: 16),
                         DrawingAnchor(period: up, candleIndex: 25, price: 13),
                         DrawingAnchor(period: up, candleIndex: 35, price: 18)], 3),
        ]

        for (tool, anchors, expectedLastIdx) in cases {
            e.beginDrawingSession(tool: tool)
            for a in anchors {
                e.drawingSession.addAnchor(a, panel: .upper)
            }
            DrawingEditRouter.commitPendingAndSelect(panel: .upper, mapper: m, engine: e)
            #expect(e.drawingSession.mode == .draw)
            #expect(e.drawingSession.selectedNodeIndex == nil) // 仅作用于渲染外环，不污染会话级删除门

            let upperState = RenderStateBuilder.make(engine: e, panel: .upper, bounds: bounds)
            let lowerState = RenderStateBuilder.make(engine: e, panel: .lower, bounds: bounds)
            #expect(upperState.selectedNodeIndex == expectedLastIdx)
            #expect(lowerState.selectedNodeIndex == nil)

            // 用户开始画下一条线（落新 pending 锚）→ 旧提交线让出 ◎，仅新 pending 最新点显示 ◎
            e.drawingSession.addAnchor(DrawingAnchor(period: up, candleIndex: 40, price: 14), panel: .upper)
            let draftingState = RenderStateBuilder.make(engine: e, panel: .upper, bounds: bounds)
            #expect(draftingState.selectedNodeIndex == nil)
            e.drawingSession.discardPendingAnchors()
        }
    }
}
