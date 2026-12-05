#if canImport(UIKit)
import CoreGraphics
import Testing
import UIKit
@testable import KlineTrainerContracts

@MainActor
@Suite("A1 Task 6：折线草稿直接拖移节点的 ChartContainerView 集成测试")
struct ChartContainerDraftNodeDragTests {
    private struct Rig {
        let engine: TrainingEngine
        let coordinator: ChartContainerView.Coordinator
        let view: KLineView
        let bounds: CGRect
    }

    private func makeRig() -> Rig {
        let bounds = CGRect(x: 0, y: 0, width: 360, height: 480)
        let engine = TrainingEngine.preview()
        engine.beginDrawingSession(tool: .polyline)
        engine.drawingSession.setSnapEnabled(false)
        engine.drawingSession.setShield(.unshielded, panel: .upper)
        engine.drawingSession.setShield(.unshielded, panel: .lower)
        let coordinator = ChartContainerView(panel: .upper, engine: engine).makeCoordinator()
        let view = KLineView(frame: bounds)
        coordinator.attach(to: view)
        coordinator.rebuildRenderState(bounds: bounds)
        return Rig(engine: engine, coordinator: coordinator, view: view, bounds: bounds)
    }

    private func mapper(for rig: Rig) -> CoordinateMapper {
        CoordinateMapper(viewport: rig.view.renderState.viewport, displayScale: rig.view.traitCollection.displayScale)
    }

    private func pendingScreenPoint(_ rig: Rig, anchorIndex: Int) throws -> CGPoint {
        let marks = DrawingPendingGeometry.elements(
            anchors: rig.engine.drawingSession.pendingAnchors,
            mapper: mapper(for: rig)
        ).marks
        guard marks.indices.contains(anchorIndex), case let .real(_, pt) = marks[anchorIndex] else {
            throw NSError(domain: "ChartContainerDraftNodeDragTests", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "pending anchor \(anchorIndex) is not .real",
            ])
        }
        return pt
    }

    @Test("A1-1: 单锚草稿可直接拖动调整，松手仍留在草稿态，继续点击追加第 2 锚并完成划线")
    func singleAnchorDraftDragThenAppendAndFinish() throws {
        let rig = makeRig()
        let s = rig.engine.drawingSession
        let vp = rig.view.renderState.viewport
        let m = mapper(for: rig)

        let p = rig.engine.upperPanel.period
        let a0 = DrawingAnchor(period: p, candleIndex: vp.startIndex, price: (vp.priceRange.min + vp.priceRange.max) / 2)
        s.addAnchor(a0, panel: .upper)
        rig.coordinator.rebuildRenderState(bounds: rig.bounds)

        let grab = try pendingScreenPoint(rig, anchorIndex: 0)
        rig.coordinator.captureNodeDragCandidateForTesting(at: grab)
        #expect(rig.coordinator.nodeDragCandidateForTesting?.mode == .polylineDraftAnchor)
        #expect(rig.coordinator.acceptNodeDragCandidateForTesting() == true)

        let dy: CGFloat = -30
        rig.coordinator.handleNodeDragForTesting(translation: CGPoint(x: 0, y: dy), phase: .began)
        #expect(s.nodeDragOwner?.mode == .polylineDraftAnchor)
        #expect(s.activeLoupeState?.pendingAnchors != nil)

        rig.coordinator.handleNodeDragForTesting(translation: CGPoint(x: 0, y: dy), phase: .changed)
        let draggedPrice = m.yToPrice(grab.y + dy)
        #expect(abs((s.nodeDragCurrent?.price ?? 0) - draggedPrice) < 0.05)

        rig.coordinator.handleNodeDragForTesting(translation: CGPoint(x: 0, y: dy), phase: .ended)
        #expect(s.nodeDragOwner == nil)
        #expect(s.activeLoupeState == nil)
        #expect(s.isPolylineDraftActive == true)
        #expect(s.pendingAnchors.count == 1)
        #expect(abs(s.pendingAnchors[0].price - draggedPrice) < 0.05)
        #expect(s.pendingDraftUndoStack.count == 2)
        #expect(rig.engine.drawings.isEmpty)

        // 松手后仍保持草稿态，点主图内 >11pt 的空白位置继续落第 2 锚并完成划线
        let secondTap = CGPoint(x: grab.x, y: min(vp.mainChartFrame.maxY - 12, draggedPointY(rig, price: draggedPrice) + 40))
        rig.coordinator.handleDrawingTapForTesting(at: secondTap)
        #expect(s.pendingAnchors.count == 2)
        #expect(DrawingEditRouter.finishPolylineDraft(engine: rig.engine) == true)
        #expect(rig.engine.drawings.count == 1)
    }

    private func draggedPointY(_ rig: Rig, price: Double) -> CGFloat {
        mapper(for: rig).priceToY(price)
    }

    @Test("A1-2: 多锚草稿拖中间节点：实时更新放大镜与渲染焦点，提交 .move 且回退/前进往返精确")
    func multiAnchorDragMiddleNodeLoupeAndUndoRedo() throws {
        let rig = makeRig()
        let s = rig.engine.drawingSession
        let vp = rig.view.renderState.viewport
        let p = rig.engine.upperPanel.period
        let span = max(vp.priceRange.max - vp.priceRange.min, 0.01)

        let a0 = DrawingAnchor(period: p, candleIndex: vp.startIndex, price: vp.priceRange.min + span * 0.25)
        let a1 = DrawingAnchor(period: p, candleIndex: vp.startIndex, price: vp.priceRange.min + span * 0.5)
        let a2 = DrawingAnchor(period: p, candleIndex: vp.startIndex, price: vp.priceRange.min + span * 0.75)
        s.addAnchor(a0, panel: .upper)
        s.addAnchor(a1, panel: .upper)
        s.addAnchor(a2, panel: .upper)
        rig.coordinator.rebuildRenderState(bounds: rig.bounds)

        let p1 = try pendingScreenPoint(rig, anchorIndex: 1)
        rig.coordinator.captureNodeDragCandidateForTesting(at: p1)
        #expect(rig.coordinator.nodeDragCandidateForTesting?.anchorIndex == 1)
        #expect(rig.coordinator.acceptNodeDragCandidateForTesting() == true)

        let dy: CGFloat = -25
        rig.coordinator.handleNodeDragForTesting(translation: CGPoint(x: 0, y: dy), phase: .began)
        rig.coordinator.handleNodeDragForTesting(translation: CGPoint(x: 0, y: dy), phase: .changed)
        #expect(s.activeLoupeState?.draggingNodeIndex == 1)
        #expect(s.activeLoupeState?.pendingAnchors?.count == 3)
        #expect(rig.view.renderState.pendingSelectedNodeIndex == 1)

        rig.coordinator.handleNodeDragForTesting(translation: CGPoint(x: 0, y: dy), phase: .ended)
        #expect(s.polylineDraftFocusedNodeIndex == 1)
        #expect(s.pendingAnchors[1] != a1)
        #expect(rig.engine.drawings.isEmpty)

        #expect(DrawingEditRouter.undoPolylineAnchor(engine: rig.engine) == true)
        #expect(s.pendingAnchors[1] == a1)
        #expect(DrawingEditRouter.redoPolylineAnchor(engine: rig.engine) == true)
        #expect(s.pendingAnchors[1] != a1)
    }

    @Test("A1-3: 轻点已有草稿节点切换 ◎ 焦点并吞掉落锚；节点外按下不捕获拖拽候选")
    func tapExistingNodeSwitchesFocusAndOutsideMissesCandidate() throws {
        let rig = makeRig()
        let s = rig.engine.drawingSession
        let vp = rig.view.renderState.viewport
        let p = rig.engine.upperPanel.period
        let span = max(vp.priceRange.max - vp.priceRange.min, 0.01)

        let a0 = DrawingAnchor(period: p, candleIndex: vp.startIndex, price: vp.priceRange.min + span * 0.25)
        let a1 = DrawingAnchor(period: p, candleIndex: vp.startIndex, price: vp.priceRange.min + span * 0.75)
        s.addAnchor(a0, panel: .upper)
        s.addAnchor(a1, panel: .upper)
        rig.coordinator.rebuildRenderState(bounds: rig.bounds)
        #expect(s.polylineDraftFocusedNodeIndex == 1)

        // 轻点 node 0 -> 不新增锚点、切焦点到 0
        let p0 = try pendingScreenPoint(rig, anchorIndex: 0)
        rig.coordinator.handleDrawingTapForTesting(at: CGPoint(x: p0.x + 2, y: p0.y - 2))
        #expect(s.pendingAnchors.count == 2)
        #expect(s.polylineDraftFocusedNodeIndex == 0)
        #expect(rig.view.renderState.pendingSelectedNodeIndex == 0)

        // 零净位移按住并松手 node 1 -> ◎ 切换并保留在 1（不退回 0），且不压 .move
        let p1 = try pendingScreenPoint(rig, anchorIndex: 1)
        rig.coordinator.captureNodeDragCandidateForTesting(at: p1)
        rig.coordinator.handleNodeDragForTesting(translation: .zero, phase: .began)
        rig.coordinator.handleNodeDragForTesting(translation: .zero, phase: .ended)
        #expect(s.polylineDraftFocusedNodeIndex == 1)
        #expect(rig.view.renderState.pendingSelectedNodeIndex == 1)
        #expect(s.pendingDraftUndoStack == [.append(a0), .append(a1)])

        // 节点外远处按下 -> 候选必须保持 nil（交给图表平移）
        rig.coordinator.captureNodeDragCandidateForTesting(at: CGPoint(x: p0.x + 120, y: p0.y))
        #expect(rig.coordinator.nodeDragCandidateForTesting == nil)
        #expect(rig.coordinator.acceptNodeDragCandidateForTesting() == false)
    }

    @Test("A1-4: .cancelled 与归属失效中止回滚当前拖移、不压 .move 且不写哨兵 ID 到正式 drawings")
    func cancelledAndAbortRollbackWithoutMutatingDrawings() throws {
        let rig = makeRig()
        let s = rig.engine.drawingSession
        let vp = rig.view.renderState.viewport
        let p = rig.engine.upperPanel.period
        let a0 = DrawingAnchor(period: p, candleIndex: vp.startIndex, price: (vp.priceRange.min + vp.priceRange.max) / 2)
        let a1 = DrawingAnchor(period: p, candleIndex: vp.startIndex, price: vp.priceRange.max)
        s.addAnchor(a0, panel: .upper)
        s.addAnchor(a1, panel: .upper)
        rig.coordinator.rebuildRenderState(bounds: rig.bounds)

        // 先构造一次可 redo 步骤（撤销 a1 后再拖动 a0 并取消）
        #expect(DrawingEditRouter.undoPolylineAnchor(engine: rig.engine) == true)
        #expect(!s.pendingDraftRedoStack.isEmpty)

        let p0 = try pendingScreenPoint(rig, anchorIndex: 0)
        rig.coordinator.captureNodeDragCandidateForTesting(at: p0)
        rig.coordinator.handleNodeDragForTesting(translation: CGPoint(x: 0, y: -30), phase: .began)
        rig.coordinator.handleNodeDragForTesting(translation: CGPoint(x: 0, y: -30), phase: .changed)
        rig.coordinator.handleNodeDragForTesting(translation: CGPoint(x: 0, y: -30), phase: .cancelled)

        #expect(s.nodeDragOwner == nil)
        #expect(s.activeLoupeState == nil)
        #expect(s.pendingAnchors == [a0])
        #expect(s.pendingDraftUndoStack == [.append(a0)])
        #expect(s.pendingDraftRedoStack == [.append(a1)])
        #expect(!rig.engine.drawings.contains(where: { $0.id == DrawingSession.polylineDraftPreviewID }))
    }
}
#endif
