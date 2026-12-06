import CoreGraphics
import Foundation
import Testing
@testable import KlineTrainerContracts

@Suite("A1 Task 1：DrawingSession 折线草稿步骤历史栈与聚焦索引契约")
@MainActor
struct PolylineDraftNodeDragTests {
    private func makeSession(tool: DrawingToolType = .polyline) -> DrawingSession {
        let s = DrawingSession()
        s.activate(tool: tool)
        return s
    }

    @Test("addAnchor 仅对 .polyline 压入 .append 步骤并聚焦最新锚点，其他工具不污染草稿历史")
    func addAnchorStepPushGatedOnPolyline() {
        let poly = makeSession(tool: .polyline)
        let a0 = DrawingAnchor(period: .m60, candleIndex: 10, price: 100)
        let a1 = DrawingAnchor(period: .m60, candleIndex: 20, price: 110)

        poly.addAnchor(a0, panel: .upper)
        #expect(poly.isPolylineDraftActive)
        #expect(poly.polylineDraftFocusedNodeIndex == 0)
        #expect(poly.pendingDraftUndoStack == [.append(a0)])
        #expect(poly.pendingDraftRedoStack.isEmpty)

        poly.addAnchor(a1, panel: .upper)
        #expect(poly.polylineDraftFocusedNodeIndex == 1)
        #expect(poly.pendingDraftUndoStack == [.append(a0), .append(a1)])

        let trend = makeSession(tool: .trend)
        trend.addAnchor(a0, panel: .upper)
        #expect(!trend.isPolylineDraftActive)
        #expect(trend.pendingDraftUndoStack.isEmpty)
        #expect(trend.polylineDraftFocusedNodeIndex == nil)
    }

    @Test("commitPolylineDraftNodeMove 压入 .move、聚焦被拖节点；零净位移既不压栈也不清空 redo")
    func commitMoveAndZeroDeltaSemantics() {
        let s = makeSession()
        let a0 = DrawingAnchor(period: .m60, candleIndex: 5, price: 100)
        let a1 = DrawingAnchor(period: .m60, candleIndex: 15, price: 120)
        let a2 = DrawingAnchor(period: .m60, candleIndex: 25, price: 140)
        s.addAnchor(a0, panel: .upper)
        s.addAnchor(a1, panel: .upper)
        s.addAnchor(a2, panel: .upper)
        #expect(s.undoPendingAnchor()) // redo = [.append(a2)]
        #expect(s.pendingDraftRedoStack == [.append(a2)])
        #expect(s.pendingRedoAnchors == [a2])

        // 零净位移：原位提交不压栈、不清空 redo
        s.commitPolylineDraftNodeMove(index: 0, to: a0)
        #expect(s.pendingDraftUndoStack == [.append(a0), .append(a1)])
        #expect(s.pendingDraftRedoStack == [.append(a2)])
        #expect(s.pendingRedoAnchors == [a2])

        // 非零净位移：更新锚点、聚焦 index 0、压入 .move、清空 redo
        let a0Moved = DrawingAnchor(period: .m60, candleIndex: 7, price: 104)
        s.commitPolylineDraftNodeMove(index: 0, to: a0Moved)
        #expect(s.pendingAnchors == [a0Moved, a1])
        #expect(s.polylineDraftFocusedNodeIndex == 0)
        #expect(s.pendingDraftUndoStack == [.append(a0), .append(a1), .move(index: 0, from: a0, to: a0Moved)])
        #expect(s.pendingDraftRedoStack.isEmpty)
        #expect(s.pendingRedoAnchors.isEmpty)
    }

    @Test("混合 .append 与 .move 的回退/前进可逆且一路回退至 0 锚点保持 Q4 草稿态")
    func mixedAppendAndMoveUndoRedoPreservesQ4() {
        let s = makeSession()
        let a0 = DrawingAnchor(period: .m60, candleIndex: 10, price: 100)
        let a1 = DrawingAnchor(period: .m60, candleIndex: 20, price: 120)
        let a0Moved = DrawingAnchor(period: .m60, candleIndex: 12, price: 108)
        let a2 = DrawingAnchor(period: .m60, candleIndex: 30, price: 115)

        s.addAnchor(a0, panel: .upper)
        s.addAnchor(a1, panel: .upper)
        s.commitPolylineDraftNodeMove(index: 0, to: a0Moved)
        s.addAnchor(a2, panel: .upper)
        #expect(s.pendingAnchors == [a0Moved, a1, a2])
        #expect(s.polylineDraftFocusedNodeIndex == 2)
        #expect(s.canUndoPolylineDraftStep)
        #expect(!s.canRedoPolylineDraftStep)

        // 回退 1：撤销 .append(a2)
        #expect(s.undoPendingAnchor())
        #expect(s.pendingAnchors == [a0Moved, a1])
        #expect(s.polylineDraftFocusedNodeIndex == 1)

        // 回退 2：撤销 .move(0, a0 -> a0Moved)
        #expect(s.undoPendingAnchor())
        #expect(s.pendingAnchors == [a0, a1])
        #expect(s.polylineDraftFocusedNodeIndex == 0)

        // 回退 3 & 4：一路退至 0 锚仍维持 Q4
        #expect(s.undoPendingAnchor())
        #expect(s.pendingAnchors == [a0])
        #expect(s.polylineDraftFocusedNodeIndex == 0)
        #expect(s.undoPendingAnchor())
        #expect(s.pendingAnchors.isEmpty)
        #expect(s.polylineDraftFocusedNodeIndex == nil)
        #expect(s.isPolylineDraftActive)
        #expect(s.pendingAnchorPanel == .upper)
        #expect(!s.undoPendingAnchor())

        // 逐级前进还原
        #expect(s.redoPendingAnchor())
        #expect(s.pendingAnchors == [a0])
        #expect(s.polylineDraftFocusedNodeIndex == 0)

        #expect(s.redoPendingAnchor())
        #expect(s.pendingAnchors == [a0, a1])
        #expect(s.polylineDraftFocusedNodeIndex == 1)

        #expect(s.redoPendingAnchor())
        #expect(s.pendingAnchors == [a0Moved, a1])
        #expect(s.polylineDraftFocusedNodeIndex == 0)

        #expect(s.redoPendingAnchor())
        #expect(s.pendingAnchors == [a0Moved, a1, a2])
        #expect(s.polylineDraftFocusedNodeIndex == 2)
        #expect(!s.redoPendingAnchor())
    }

    @Test("focusPolylineDraftNode 与 fail-closed 边界守卫")
    func focusPolylineDraftNodeContract() {
        let s = makeSession(tool: .trend)
        let a0 = DrawingAnchor(period: .m60, candleIndex: 5, price: 100)
        s.addAnchor(a0, panel: .upper)
        // 非折线草稿态 fail-closed
        s.focusPolylineDraftNode(at: 0)
        #expect(s.polylineDraftFocusedNodeIndex == nil)

        let poly = makeSession(tool: .polyline)
        poly.addAnchor(a0, panel: .upper)
        poly.addAnchor(DrawingAnchor(period: .m60, candleIndex: 9, price: 110), panel: .upper)
        poly.focusPolylineDraftNode(at: 0)
        #expect(poly.polylineDraftFocusedNodeIndex == 0)

        // 越界下标拒改
        poly.focusPolylineDraftNode(at: 5)
        #expect(poly.polylineDraftFocusedNodeIndex == 0)
        poly.focusPolylineDraftNode(at: -1)
        #expect(poly.polylineDraftFocusedNodeIndex == 0)

        poly.focusPolylineDraftNode(at: nil)
        #expect(poly.polylineDraftFocusedNodeIndex == nil)
    }

    @Test("discardPendingAnchors 与 commitPending 清栈及仅清 .polylineDraftAnchor 拖动态")
    func discardAndCommitCleanupAndNodeDragOwnership() {
        let s = makeSession()
        let a0 = DrawingAnchor(period: .m60, candleIndex: 4, price: 50)
        let a1 = DrawingAnchor(period: .m60, candleIndex: 8, price: 60)
        s.addAnchor(a0, panel: .upper)
        s.addAnchor(a1, panel: .upper)

        // 先测非草稿 nodeDragOwner 不被 discardPendingAnchors 误清
        let committedOwner = DrawingSession.NodeDragOwner(
            panel: .upper, drawingID: "D1", anchorIndex: 0, grabPoint: .zero, mode: .singleAnchor
        )
        s.beginNodeDrag(committedOwner, payload: .single(a0))
        s.discardPendingAnchors()
        #expect(s.nodeDragOwner == committedOwner)
        #expect(s.pendingDraftUndoStack.isEmpty)
        #expect(s.pendingDraftRedoStack.isEmpty)
        #expect(s.polylineDraftFocusedNodeIndex == nil)
        s.endNodeDrag()

        // 再测 .polylineDraftAnchor 拖动态会被 discardPendingAnchors 安全清理
        s.addAnchor(a0, panel: .upper)
        let draftOwner = DrawingSession.NodeDragOwner(
            panel: .upper,
            drawingID: DrawingSession.polylineDraftPreviewID,
            anchorIndex: 0,
            grabPoint: .zero,
            mode: .polylineDraftAnchor
        )
        let moved = DrawingAnchor(period: .m60, candleIndex: 6, price: 55)
        s.beginNodeDrag(draftOwner, payload: .polylineDraft(original: a0, current: moved))
        #expect(DrawingSession.polylineDraftPreviewID == "__polyline_draft_preview__")
        #expect(s.nodeDragCurrent == moved)

        s.discardPendingAnchors()
        #expect(s.nodeDragOwner == nil)
        #expect(s.nodeDragPayload == nil)
        #expect(!s.isPolylineDraftActive)

        // commitPending 后草稿历史栈同样清空
        s.addAnchor(a0, panel: .upper)
        s.addAnchor(a1, panel: .upper)
        let obj = s.commitPending(panelPosition: 0)
        #expect(obj != nil)
        #expect(s.pendingDraftUndoStack.isEmpty)
        #expect(s.pendingDraftRedoStack.isEmpty)
        #expect(s.polylineDraftFocusedNodeIndex == nil)
    }

    // MARK: - Task 6 Router 协同测试

    private func makeRouterMapper(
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

    @Test("Router: polylineDraftNodeDragPreconditions 校验草稿态/工具/面板/review/shield 门控")
    func routerDraftPreconditions() {
        let e = TrainingEngine.preview()
        let p = e.upperPanel.period
        let mapper = makeRouterMapper()
        e.beginDrawingSession(tool: .polyline)
        e.drawingSession.setViewportMapper(mapper, panel: .upper)
        e.drawingSession.setShield(.unshielded, panel: .upper)

        // 空锚拒收
        #expect(!DrawingEditRouter.polylineDraftNodeDragPreconditions(engine: e, panel: .upper, point: .zero))

        // 单锚与多锚草稿：仅归属面板且无 shield 遮挡时放行
        let a0 = DrawingAnchor(period: p, candleIndex: 5, price: 12)
        e.drawingSession.addAnchor(a0, panel: .upper)
        #expect(DrawingEditRouter.polylineDraftNodeDragPreconditions(engine: e, panel: .upper, point: CGPoint(x: 50, y: 50)))
        #expect(!DrawingEditRouter.polylineDraftNodeDragPreconditions(engine: e, panel: .lower, point: CGPoint(x: 50, y: 50)))

        // shield 遮挡 / .pending 拒收
        e.drawingSession.setShield(.pending, panel: .upper)
        #expect(!DrawingEditRouter.polylineDraftNodeDragPreconditions(engine: e, panel: .upper, point: CGPoint(x: 50, y: 50)))
        e.drawingSession.setShield(.rect(CGRect(x: 0, y: 0, width: 100, height: 100)), panel: .upper)
        #expect(!DrawingEditRouter.polylineDraftNodeDragPreconditions(engine: e, panel: .upper, point: CGPoint(x: 50, y: 50)))
        #expect(DrawingEditRouter.polylineDraftNodeDragPreconditions(engine: e, panel: .upper, point: CGPoint(x: 200, y: 200)))
        e.drawingSession.setShield(.unshielded, panel: .upper)
        e.drawingSession.setTextInputShield(CGRect(x: 190, y: 190, width: 20, height: 20), panel: .upper)
        #expect(!DrawingEditRouter.polylineDraftNodeDragPreconditions(engine: e, panel: .upper, point: CGPoint(x: 200, y: 200)))
        e.drawingSession.setTextInputShield(nil, panel: .upper)

        // 切到 .select 或非 .polyline 工具拒收
        e.drawingSession.setMode(.select)
        #expect(!DrawingEditRouter.polylineDraftNodeDragPreconditions(engine: e, panel: .upper, point: CGPoint(x: 50, y: 50)))
        e.beginDrawingSession(tool: .trend)
        e.drawingSession.addAnchor(a0, panel: .upper)
        #expect(!DrawingEditRouter.polylineDraftNodeDragPreconditions(engine: e, panel: .upper, point: CGPoint(x: 50, y: 50)))

        // P5：review 模式放行新复盘折线草稿拖节点
        let reviewEngine = TrainingEngine.preview(mode: .review)
        reviewEngine.beginDrawingSession(tool: .polyline)
        reviewEngine.drawingSession.setShield(.unshielded, panel: .upper)
        reviewEngine.drawingSession.addAnchor(a0, panel: .upper)
        #expect(DrawingEditRouter.polylineDraftNodeDragPreconditions(engine: reviewEngine, panel: .upper, point: CGPoint(x: 50, y: 50)))
    }

    @Test("Router: handlePolylineDraftNodeTapIfHit 命中节点切换 ◎ 且不增锚，未命中返回 false")
    func routerTapToFocusExistingDraftNode() {
        let e = TrainingEngine.preview()
        let p = e.upperPanel.period
        let mapper = makeRouterMapper()
        e.beginDrawingSession(tool: .polyline)
        e.drawingSession.setViewportMapper(mapper, panel: .upper)

        let a0 = DrawingAnchor(period: p, candleIndex: 10, price: 12)
        let a1 = DrawingAnchor(period: p, candleIndex: 20, price: 16)
        e.drawingSession.addAnchor(a0, panel: .upper)
        e.drawingSession.addAnchor(a1, panel: .upper)
        #expect(e.drawingSession.polylineDraftFocusedNodeIndex == 1)

        guard case let .real(_, p0) = DrawingPendingGeometry.elements(
            anchors: e.drawingSession.pendingAnchors,
            mapper: mapper
        ).marks[0] else {
            Issue.record("pending mark 0 应为 .real")
            return
        }
        let hit = DrawingEditRouter.handlePolylineDraftNodeTapIfHit(
            point: CGPoint(x: p0.x + 3, y: p0.y - 3),
            panel: .upper,
            mapper: mapper,
            engine: e
        )
        #expect(hit == true)
        #expect(e.drawingSession.polylineDraftFocusedNodeIndex == 0)
        #expect(e.drawingSession.pendingAnchors.count == 2)
        #expect(e.drawingSession.pendingDraftUndoStack == [.append(a0), .append(a1)])

        // 未命中空画布返回 false，焦点与栈不变
        let missed = DrawingEditRouter.handlePolylineDraftNodeTapIfHit(
            point: CGPoint(x: 500, y: 300),
            panel: .upper,
            mapper: mapper,
            engine: e
        )
        #expect(missed == false)
        #expect(e.drawingSession.polylineDraftFocusedNodeIndex == 0)

        // 拖动进行中吞掉 tap 检查（返回 false，不改焦点）
        let owner = DrawingSession.NodeDragOwner(
            panel: .upper,
            drawingID: DrawingSession.polylineDraftPreviewID,
            anchorIndex: 1,
            grabPoint: .zero,
            mode: .polylineDraftAnchor
        )
        e.drawingSession.beginNodeDrag(owner, payload: .polylineDraft(original: a1, current: a1))
        #expect(DrawingEditRouter.handlePolylineDraftNodeTapIfHit(point: p0, panel: .upper, mapper: mapper, engine: e) == false)
        #expect(e.drawingSession.polylineDraftFocusedNodeIndex == 0)
        e.drawingSession.endNodeDrag()
    }

    @Test("Router: canUndo/canRedoPolylineAnchor 支持纯 .move 历史、0 锚 redo、拖动锁灰，完成划线清空草稿栈并落单条 DrawingsDelta")
    func routerUndoRedoMoveAndFinishCycle() {
        let e = TrainingEngine.preview()
        let p = e.upperPanel.period
        let mapper = makeRouterMapper()
        e.beginDrawingSession(tool: .polyline)
        e.drawingSession.setViewportMapper(mapper, panel: .upper)

        let a0 = DrawingAnchor(period: p, candleIndex: 5, price: 12)
        let a0Moved = DrawingAnchor(period: p, candleIndex: 8, price: 15)
        let a1 = DrawingAnchor(period: p, candleIndex: 20, price: 17)

        e.drawingSession.addAnchor(a0, panel: .upper)
        e.drawingSession.commitPolylineDraftNodeMove(index: 0, to: a0Moved)
        #expect(DrawingEditRouter.canUndoPolylineAnchor(engine: e))
        #expect(!DrawingEditRouter.canRedoPolylineAnchor(engine: e))

        // nodeDragInFlight 时回退/前进锁灰
        let owner = DrawingSession.NodeDragOwner(
            panel: .upper,
            drawingID: DrawingSession.polylineDraftPreviewID,
            anchorIndex: 0,
            grabPoint: .zero,
            mode: .polylineDraftAnchor
        )
        e.drawingSession.beginNodeDrag(owner, payload: .polylineDraft(original: a0Moved, current: a0Moved))
        #expect(!DrawingEditRouter.canUndoPolylineAnchor(engine: e))
        #expect(!DrawingEditRouter.canRedoPolylineAnchor(engine: e))
        e.drawingSession.endNodeDrag()

        // 连续回退 .move 与 .append 到 0 锚保留草稿态，再逐步前进
        #expect(DrawingEditRouter.undoPolylineAnchor(engine: e) == true)
        #expect(e.drawingSession.pendingAnchors == [a0])
        #expect(DrawingEditRouter.canUndoPolylineAnchor(engine: e))
        #expect(DrawingEditRouter.canRedoPolylineAnchor(engine: e))

        #expect(DrawingEditRouter.undoPolylineAnchor(engine: e) == true)
        #expect(e.drawingSession.pendingAnchors.isEmpty)
        #expect(e.drawingSession.isPolylineDraftActive)
        #expect(!DrawingEditRouter.canUndoPolylineAnchor(engine: e))
        #expect(DrawingEditRouter.canRedoPolylineAnchor(engine: e))

        #expect(DrawingEditRouter.redoPolylineAnchor(engine: e) == true)
        #expect(DrawingEditRouter.redoPolylineAnchor(engine: e) == true)
        #expect(e.drawingSession.pendingAnchors == [a0Moved])

        // 追加第 2 锚后完成划线 -> 主撤销栈仅 1 条整线 delta，草稿栈归零
        e.drawingSession.addAnchor(a1, panel: .upper)
        #expect(DrawingEditRouter.finishPolylineDraft(engine: e) == true)
        #expect(e.drawings.count == 1)
        #expect(e.drawings[0].anchors == [a0Moved, a1])
        #expect(e.drawingSession.pendingDraftUndoStack.isEmpty)
        #expect(e.drawingSession.pendingDraftRedoStack.isEmpty)
        #expect(DrawingEditRouter.undo(engine: e) == true)
        #expect(e.drawings.isEmpty)
    }

    @Test("Router: 切周期清空草稿节点拖动态与步骤历史栈")
    func periodSwitchClearsDraftDragAndStacks() {
        let (e, _) = TrainingEngineInteractionTests.engineMultiPeriod()
        e.recordRenderBounds(CGRect(x: 0, y: 0, width: 320, height: 480), panel: .upper)
        e.recordRenderBounds(CGRect(x: 0, y: 0, width: 320, height: 480), panel: .lower)
        e.beginDrawingSession(tool: .polyline)
        let p = e.upperPanel.period
        let a0 = DrawingAnchor(period: p, candleIndex: 0, price: 10)
        e.drawingSession.addAnchor(a0, panel: .upper)
        let owner = DrawingSession.NodeDragOwner(
            panel: .upper,
            drawingID: DrawingSession.polylineDraftPreviewID,
            anchorIndex: 0,
            grabPoint: .zero,
            mode: .polylineDraftAnchor
        )
        e.drawingSession.beginNodeDrag(owner, payload: .polylineDraft(original: a0, current: a0))
        e.switchPeriodCombo(direction: .toSmaller)
        #expect(!e.drawingSession.isPolylineDraftActive)
        #expect(e.drawingSession.nodeDragOwner == nil)
        #expect(e.drawingSession.pendingDraftUndoStack.isEmpty)
        #expect(e.drawingSession.pendingDraftRedoStack.isEmpty)
    }
}
