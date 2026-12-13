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

    private func makeMultiCandleRig(candleCount: Int = 80, initialTick: Int = 40) -> Rig {
        let bounds = CGRect(x: 0, y: 0, width: 360, height: 480)
        let candles = (0..<candleCount).map {
            KLineCandle(
                period: .m3,
                datetime: Int64($0) * 180,
                open: 10,
                high: 12,
                low: 8,
                close: 10 + Double($0 % 5) * 0.2,
                volume: 1000,
                amount: nil,
                ma66: nil,
                bollUpper: nil,
                bollMid: nil,
                bollLower: nil,
                macdDiff: nil,
                macdDea: nil,
                macdBar: nil,
                globalIndex: $0,
                endGlobalIndex: $0
            )
        }
        let engine = TrainingEngine(
            flow: NormalFlow(fees: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true), maxTick: candleCount - 1),
            allCandles: [.m3: candles],
            maxTick: candleCount - 1,
            initialTick: initialTick,
            initialCapital: 100_000,
            initialCashBalance: 100_000,
            initialUpperPeriod: .m3,
            initialLowerPeriod: .m3
        )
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

    @Test("折线快速连点混入微滑（对角/短竖向/微水平）全部逐击落锚不吞点")
    func rapidPolylineTapsWithMicroSlipNeverDropAnchors() {
        let rig = makeMultiCandleRig()
        rig.coordinator.arbiterForTesting.drawingMode = true
        let s = rig.engine.drawingSession
        let vp = rig.view.renderState.viewport
        let m = mapper(for: rig)
        let midY = (vp.mainChartFrame.minY + vp.mainChartFrame.maxY) / 2
        let xAt: (Int) -> CGFloat = { offset in
            let idx = min(vp.startIndex + max(vp.visibleCount - 1, 0), vp.startIndex + offset)
            return m.indexToX(idx)
        }

        // 1) 干净轻点
        let p0 = CGPoint(x: xAt(1), y: midY - 40)
        rig.coordinator.arbiterForTesting.handleTapForTesting(at: p0)

        // 2) 对角微滑（9pt x 9pt ≈ 12.7pt，singlePanStep 停在 .idle）
        let p1 = CGPoint(x: xAt(5), y: midY + 35)
        rig.coordinator.arbiterForTesting.handleSinglePanForTesting(
            phase: .began, location: p1, translation: .zero
        )
        rig.coordinator.arbiterForTesting.handleSinglePanForTesting(
            phase: .changed, location: CGPoint(x: p1.x + 9, y: p1.y + 9), translation: CGPoint(x: 9, y: 9)
        )
        rig.coordinator.arbiterForTesting.handleSinglePanForTesting(
            phase: .ended, location: CGPoint(x: p1.x + 9, y: p1.y + 9), translation: CGPoint(x: 9, y: 9),
            velocityX: 40, velocityY: 40
        )

        // 3) 短竖向微滑（14pt，未达切周期阈值，停在 .verticalRejected）
        let p2 = CGPoint(x: xAt(9), y: midY - 25)
        rig.coordinator.arbiterForTesting.handleSinglePanForTesting(
            phase: .began, location: p2, translation: .zero
        )
        rig.coordinator.arbiterForTesting.handleSinglePanForTesting(
            phase: .changed, location: CGPoint(x: p2.x + 1, y: p2.y + 14), translation: CGPoint(x: 1, y: 14)
        )
        rig.coordinator.arbiterForTesting.handleSinglePanForTesting(
            phase: .ended, location: CGPoint(x: p2.x + 1, y: p2.y + 14), translation: CGPoint(x: 1, y: 14),
            velocityX: 10, velocityY: 120
        )

        // 4) 微水平抖动（总位移 12pt <= 18pt，已发射水平 delta 2pt <= 4pt）
        let p3 = CGPoint(x: xAt(13), y: midY + 25)
        rig.coordinator.arbiterForTesting.handleSinglePanForTesting(
            phase: .began, location: p3, translation: .zero
        )
        rig.coordinator.arbiterForTesting.handleSinglePanForTesting(
            phase: .changed, location: CGPoint(x: p3.x + 10, y: p3.y), translation: CGPoint(x: 10, y: 0),
            velocityX: 60, velocityY: 0
        )
        rig.coordinator.arbiterForTesting.handleSinglePanForTesting(
            phase: .ended, location: CGPoint(x: p3.x + 12, y: p3.y), translation: CGPoint(x: 12, y: 0),
            velocityX: 60, velocityY: 0
        )

        #expect(s.pendingAnchors.count == 4)
        #expect(abs(rig.engine.upperPanel.offset) <= 2.5)

        // 验证恢复的锚点落在 touch-down 起点 p3 而非抬起终点
        if s.pendingAnchors.count == 4 {
            let refreshedMapper = mapper(for: rig)
            let expectedX3 = refreshedMapper.indexToX(s.pendingAnchors[3].candleIndex)
            #expect(abs(expectedX3 - p3.x) <= max(refreshedMapper.viewport.geometry.candleStep, 12))
        }
    }

    @Test("真实水平平移/真竖滑切周期/取消手势/非画线态微滑/双指接管均不误恢复为点击")
    func realPansSwipesAndCancelledDoNotRecoverAsTap() {
        let rig = makeMultiCandleRig()
        let arbiter = rig.coordinator.arbiterForTesting
        arbiter.drawingMode = true
        let s = rig.engine.drawingSession
        let vp = rig.view.renderState.viewport
        let m = mapper(for: rig)
        let midY = (vp.mainChartFrame.minY + vp.mainChartFrame.maxY) / 2
        let centerIdx = vp.startIndex + max(vp.visibleCount / 2, 0)
        let center = CGPoint(x: m.indexToX(centerIdx), y: midY)

        // 1) 真实水平平移（60pt）
        arbiter.handleSinglePanForTesting(phase: .began, location: center, translation: .zero)
        arbiter.handleSinglePanForTesting(phase: .changed, location: CGPoint(x: center.x + 30, y: center.y), translation: CGPoint(x: 30, y: 0), velocityX: 300)
        arbiter.handleSinglePanForTesting(phase: .ended, location: CGPoint(x: center.x + 60, y: center.y), translation: CGPoint(x: 60, y: 0), velocityX: 400)
        #expect(s.pendingAnchors.isEmpty)

        // 2) 真实竖滑切周期（48pt）
        arbiter.handleSinglePanForTesting(phase: .began, location: center, translation: .zero)
        arbiter.handleSinglePanForTesting(phase: .changed, location: CGPoint(x: center.x, y: center.y - 48), translation: CGPoint(x: 0, y: -48), velocityY: -600)
        arbiter.handleSinglePanForTesting(phase: .ended, location: CGPoint(x: center.x, y: center.y - 48), translation: CGPoint(x: 0, y: -48), velocityY: -600)
        #expect(s.pendingAnchors.isEmpty)

        // 3) .cancelled 微滑不落锚
        arbiter.handleSinglePanForTesting(phase: .began, location: center, translation: .zero)
        arbiter.handleSinglePanForTesting(phase: .changed, location: CGPoint(x: center.x + 6, y: center.y + 6), translation: CGPoint(x: 6, y: 6))
        arbiter.handleSinglePanForTesting(phase: .cancelled, location: CGPoint(x: center.x + 6, y: center.y + 6), translation: CGPoint(x: 6, y: 6))
        #expect(s.pendingAnchors.isEmpty)

        // 4) 双指/接管打断进行中的微滑后（supersede 触发 .cancelled）不落锚，且不串扰后续手势
        arbiter.handleSinglePanForTesting(phase: .began, location: center, translation: .zero)
        arbiter.handleSinglePanForTesting(phase: .changed, location: CGPoint(x: center.x + 9, y: center.y), translation: CGPoint(x: 9, y: 0))
        arbiter.crosshairMode = true
        arbiter.handleSinglePanForTesting(phase: .cancelled, location: CGPoint(x: center.x + 9, y: center.y), translation: CGPoint(x: 9, y: 0))
        arbiter.crosshairMode = false
        #expect(s.pendingAnchors.isEmpty)

        // 5) 非画线态（normal mode）微滑不触发 onChartTap / onNonDrawingTap
        arbiter.drawingMode = false
        var chartTapCount = 0
        var nonDrawingTapCount = 0
        arbiter.onChartTap = { _ in chartTapCount += 1 }
        arbiter.onNonDrawingTap = { nonDrawingTapCount += 1 }
        arbiter.handleSinglePanForTesting(phase: .began, location: center, translation: .zero)
        arbiter.handleSinglePanForTesting(phase: .changed, location: CGPoint(x: center.x + 8, y: center.y + 8), translation: CGPoint(x: 8, y: 8))
        arbiter.handleSinglePanForTesting(phase: .ended, location: CGPoint(x: center.x + 8, y: center.y + 8), translation: CGPoint(x: 8, y: 8))
        #expect(chartTapCount == 0)
        #expect(nonDrawingTapCount == 0)
    }

    @Test("紧凑折线草稿 15pt 处继续落锚不误切焦点，11pt 内仍切焦点，iPad 16pt 拖拽边缘节点仍可用，静止连点视口一致")
    func compactDraftTapAppendsWhileEdgeDragAndFocusStayIntact() throws {
        let rig = makeMultiCandleRig()
        let s = rig.engine.drawingSession
        let vp = rig.view.renderState.viewport
        let p = rig.engine.upperPanel.period
        let span = max(vp.priceRange.max - vp.priceRange.min, 0.01)
        let a0 = DrawingAnchor(period: p, candleIndex: vp.startIndex, price: vp.priceRange.min + span * 0.25)
        let aEdge = DrawingAnchor(period: p, candleIndex: max(vp.startIndex, vp.startIndex + vp.visibleCount - 1), price: vp.priceRange.min + span * 0.75)
        s.addAnchor(a0, panel: .upper)
        s.addAnchor(aEdge, panel: .upper)
        rig.coordinator.rebuildRenderState(bounds: rig.bounds)
        let baselineViewport = rig.view.renderState.viewport

        let p0 = try pendingScreenPoint(rig, anchorIndex: 0)
        let pEdge = try pendingScreenPoint(rig, anchorIndex: 1)
        #expect(abs(pEdge.x - p0.x) > 50)

        // 15pt 偏移点击：若在 iPad/Catalyst 上曾误用 20pt 会切焦点吞点；修复后应正常落第 3 锚
        rig.coordinator.handleDrawingTapForTesting(at: CGPoint(x: p0.x, y: p0.y - 15))
        #expect(s.pendingAnchors.count == 3)
        #expect(rig.view.renderState.viewport == baselineViewport)

        // 8pt 偏移点击（<= 11pt）：仍切焦点到 node 0
        rig.coordinator.handleDrawingTapForTesting(at: CGPoint(x: p0.x + 6, y: p0.y - 5))
        #expect(s.pendingAnchors.count == 3)
        #expect(s.polylineDraftFocusedNodeIndex == 0)

        // 边缘节点 16pt 内按下拖点候选（Catalyst/iPad 为 20pt）：仍能捕获草稿节点拖拽
        if AppOrientationController.currentDeviceFamily == .padOrDesktop {
            rig.coordinator.captureNodeDragCandidateForTesting(at: CGPoint(x: pEdge.x - 16, y: pEdge.y))
            #expect(rig.coordinator.nodeDragCandidateForTesting?.anchorIndex == 1)
            #expect(rig.coordinator.nodeDragCandidateForTesting?.mode == .polylineDraftAnchor)
        }
    }
}
#endif
