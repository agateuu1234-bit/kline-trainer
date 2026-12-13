import Testing
import CoreGraphics
@testable import KlineTrainerContracts

@MainActor
@Suite("P1c-6：折线 N 锚状态机、独立锚点撤销栈与 Q4/Q5/Q14/N1–N6/N11 路由")
struct PolylineDraftRouterTests {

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

    private func engineInPolylineDraw() -> TrainingEngine {
        let e = TrainingEngine.preview()
        e.beginDrawingSession(tool: .polyline)
        e.drawingSession.setViewportMapper(mapper(), panel: .upper)
        e.drawingSession.setViewportMapper(mapper(), panel: .lower)
        return e
    }

    @Test("N1: 选中 .polyline 保持常规底栏 → 落 1 锚切 4 键 → 逐点落 4 锚不自动提交 → 点完成划线持久化 4 锚折线并切回常规底栏")
    func n1_polylineMultiAnchorDraftAndFinish() {
        let e = engineInPolylineDraw()
        let p = e.upperPanel.period
        #expect(!e.drawingSession.isPolylineDraftActive)
        #expect(!DrawingEditRouter.isPolylineDraftBarActive(engine: e))

        let a0 = DrawingAnchor(period: p, candleIndex: 5, price: 12)
        let a1 = DrawingAnchor(period: p, candleIndex: 15, price: 16)
        let a2 = DrawingAnchor(period: p, candleIndex: 25, price: 13)
        let a3 = DrawingAnchor(period: p, candleIndex: 35, price: 18)

        e.drawingSession.addAnchor(a0, panel: .upper)
        #expect(e.drawingSession.isPolylineDraftActive)
        #expect(DrawingEditRouter.isPolylineDraftBarActive(engine: e))
        #expect(e.drawingSession.pendingAnchors == [a0])
        #expect(e.drawings.isEmpty)

        e.drawingSession.addAnchor(a1, panel: .upper)
        e.drawingSession.addAnchor(a2, panel: .upper)
        e.drawingSession.addAnchor(a3, panel: .upper)
        #expect(e.drawingSession.pendingAnchors.count == 4)
        #expect(e.drawings.isEmpty)

        #expect(DrawingEditRouter.canFinishPolylineDraft(engine: e))
        #expect(DrawingEditRouter.finishPolylineDraft(engine: e) == true)

        #expect(e.drawings.count == 1)
        #expect(e.drawings[0].toolType == .polyline)
        #expect(e.drawings[0].anchors == [a0, a1, a2, a3])
        #expect(!e.drawingSession.isPolylineDraftActive)
        #expect(!DrawingEditRouter.isPolylineDraftBarActive(engine: e))
        #expect(e.drawingSession.pendingAnchors.isEmpty)
        #expect(e.drawingSession.pendingRedoAnchors.isEmpty)
        // D82 & D38: 提交后连续画线态保留 .polyline，且训练模式自动选中刚提交的折线
        #expect(e.drawingSession.drawingModeActive == true)
        #expect(e.drawingSession.mode == .draw)
        #expect(e.drawingSession.activeDrawingTool == .polyline)
        #expect(e.drawingSession.selectedDrawingID == e.drawings[0].id)
        #expect(e.drawingSession.selectedPanel == .upper)
    }

    @Test("N2 & Q5(2A): 仅 1 锚禁止完成且保留第 1 锚；>=2 锚重合不可见经 isDrawingVisible fail-closed 丢弃")
    func n2_q5_singleAnchorRejectedRetainingDraft_coincidentRejectedDiscarded() {
        let e = engineInPolylineDraw()
        let p = e.upperPanel.period
        let a0 = DrawingAnchor(period: p, candleIndex: 10, price: 14)

        e.drawingSession.addAnchor(a0, panel: .upper)
        #expect(!DrawingEditRouter.canFinishPolylineDraft(engine: e))
        #expect(DrawingEditRouter.finishPolylineDraft(engine: e) == false)
        // Q5=2A：保留已有第 1 锚与 4 键画制态
        #expect(e.drawings.isEmpty)
        #expect(e.drawingSession.isPolylineDraftActive == true)
        #expect(e.drawingSession.pendingAnchors == [a0])

        // 同点第 2 锚 -> UI 可点完成，但几何重合不可见，提交 fail-closed 丢弃
        e.drawingSession.addAnchor(a0, panel: .upper)
        #expect(DrawingEditRouter.canFinishPolylineDraft(engine: e))
        #expect(DrawingEditRouter.finishPolylineDraft(engine: e) == false)
        #expect(e.drawings.isEmpty)
        #expect(!e.drawingSession.isPolylineDraftActive)
        #expect(e.drawingSession.pendingAnchors.isEmpty)
        #expect(e.drawingSession.selectedDrawingID == nil)
    }

    @Test("N3: 取消划线丢弃所有待提交锚与前进栈、不入库、回常规底栏并保持 .polyline draw 态")
    func n3_cancelPolylineDraftDiscardsPendingAndReturnsToNormalBar() {
        let e = engineInPolylineDraw()
        let p = e.upperPanel.period
        e.drawingSession.addAnchor(DrawingAnchor(period: p, candleIndex: 5, price: 12), panel: .upper)
        e.drawingSession.addAnchor(DrawingAnchor(period: p, candleIndex: 15, price: 15), panel: .upper)
        e.drawingSession.addAnchor(DrawingAnchor(period: p, candleIndex: 25, price: 13), panel: .upper)
        #expect(DrawingEditRouter.undoPolylineAnchor(engine: e) == true)
        #expect(DrawingEditRouter.canRedoPolylineAnchor(engine: e))

        #expect(DrawingEditRouter.canCancelPolylineDraft(engine: e))
        DrawingEditRouter.cancelPolylineDraft(engine: e)

        #expect(e.drawings.isEmpty)
        #expect(!e.drawingSession.isPolylineDraftActive)
        #expect(!DrawingEditRouter.isPolylineDraftBarActive(engine: e))
        #expect(e.drawingSession.pendingAnchors.isEmpty)
        #expect(e.drawingSession.pendingAnchorPanel == nil)
        #expect(e.drawingSession.pendingRedoAnchors.isEmpty)
        #expect(!DrawingEditRouter.canUndoPolylineAnchor(engine: e))
        #expect(!DrawingEditRouter.canRedoPolylineAnchor(engine: e))
        #expect(e.drawingSession.drawingModeActive == true)
        #expect(e.drawingSession.mode == .draw)
        #expect(e.drawingSession.activeDrawingTool == .polyline)
        #expect(!e.canUndoDrawing)
        #expect(!e.canRedoDrawing)
    }

    @Test("N4: 锚点级回退/前进往返，回退后再落新锚立即清空前进栈")
    func n4_anchorUndoRedoAndNewAnchorClearsRedo() {
        let e = engineInPolylineDraw()
        let p = e.upperPanel.period
        let a = DrawingAnchor(period: p, candleIndex: 5, price: 12)
        let b = DrawingAnchor(period: p, candleIndex: 15, price: 16)
        let c = DrawingAnchor(period: p, candleIndex: 25, price: 14)
        let d = DrawingAnchor(period: p, candleIndex: 35, price: 18)

        e.drawingSession.addAnchor(a, panel: .upper)
        e.drawingSession.addAnchor(b, panel: .upper)
        e.drawingSession.addAnchor(c, panel: .upper)
        #expect(DrawingEditRouter.canUndoPolylineAnchor(engine: e))
        #expect(!DrawingEditRouter.canRedoPolylineAnchor(engine: e))

        #expect(DrawingEditRouter.undoPolylineAnchor(engine: e) == true)
        #expect(e.drawingSession.pendingAnchors == [a, b])
        #expect(e.drawingSession.pendingRedoAnchors == [c])
        #expect(DrawingEditRouter.canRedoPolylineAnchor(engine: e))

        #expect(DrawingEditRouter.redoPolylineAnchor(engine: e) == true)
        #expect(e.drawingSession.pendingAnchors == [a, b, c])
        #expect(e.drawingSession.pendingRedoAnchors.isEmpty)
        #expect(!DrawingEditRouter.canRedoPolylineAnchor(engine: e))

        #expect(DrawingEditRouter.undoPolylineAnchor(engine: e) == true)
        #expect(DrawingEditRouter.undoPolylineAnchor(engine: e) == true)
        #expect(e.drawingSession.pendingAnchors == [a])
        #expect(e.drawingSession.pendingRedoAnchors == [c, b])

        // 回退后再落新锚 d -> 前进栈必须立即清空
        e.drawingSession.addAnchor(d, panel: .upper)
        #expect(e.drawingSession.pendingAnchors == [a, d])
        #expect(e.drawingSession.pendingRedoAnchors.isEmpty)
        #expect(!DrawingEditRouter.canRedoPolylineAnchor(engine: e))
    }

    @Test("N5 & Q4(1A): 全部回退到 0 锚保留 4 键画制态与面板归属，完成与回退置灰，可前进恢复或取消退出")
    func n5_q4_undoToZeroAnchorsStaysInDraftAndAllowsRedo() {
        let e = engineInPolylineDraw()
        let p = e.upperPanel.period
        let a = DrawingAnchor(period: p, candleIndex: 8, price: 13)
        let b = DrawingAnchor(period: p, candleIndex: 18, price: 17)

        e.drawingSession.addAnchor(a, panel: .upper)
        e.drawingSession.addAnchor(b, panel: .upper)
        #expect(DrawingEditRouter.undoPolylineAnchor(engine: e) == true)
        #expect(DrawingEditRouter.undoPolylineAnchor(engine: e) == true)
        #expect(DrawingEditRouter.undoPolylineAnchor(engine: e) == false)

        #expect(e.drawingSession.pendingAnchors.isEmpty)
        #expect(e.drawingSession.isPolylineDraftActive == true)
        #expect(DrawingEditRouter.isPolylineDraftBarActive(engine: e) == true)
        #expect(e.drawingSession.pendingAnchorPanel == .upper)
        #expect(!DrawingEditRouter.canUndoPolylineAnchor(engine: e))
        #expect(!DrawingEditRouter.canFinishPolylineDraft(engine: e))
        #expect(DrawingEditRouter.canRedoPolylineAnchor(engine: e))
        #expect(DrawingEditRouter.canCancelPolylineDraft(engine: e))

        // Q4 前进恢复第 1 锚
        #expect(DrawingEditRouter.redoPolylineAnchor(engine: e) == true)
        #expect(e.drawingSession.pendingAnchors == [a])
        #expect(DrawingEditRouter.canUndoPolylineAnchor(engine: e))
        #expect(!DrawingEditRouter.canFinishPolylineDraft(engine: e))

        // 再退回 0 锚后点击取消划线正常退出 4 键态
        #expect(DrawingEditRouter.undoPolylineAnchor(engine: e) == true)
        DrawingEditRouter.cancelPolylineDraft(engine: e)
        #expect(!e.drawingSession.isPolylineDraftActive)
        #expect(!DrawingEditRouter.isPolylineDraftBarActive(engine: e))
        #expect(e.drawingSession.pendingAnchorPanel == nil)
        #expect(e.drawingSession.pendingRedoAnchors.isEmpty)
    }

    @Test("N6: 两套撤销栈严格隔离 —— 锚点回退不改 DrawingsDelta 栈，完成提交后主栈单步撤销/重做整条折线")
    func n6_isolatedUndoStacksBetweenAnchorDraftAndDrawingsDelta() {
        let e = TrainingEngine.preview()
        let p = e.upperPanel.period
        e.drawingSession.setViewportMapper(mapper(), panel: .upper)

        // 先画一条水平线进入主 DrawingsDelta 撤销栈
        e.beginDrawingSession(tool: .horizontal)
        e.drawingSession.addAnchor(DrawingAnchor(period: p, candleIndex: 5, price: 14), panel: .upper)
        DrawingEditRouter.commitPendingAndSelect(panel: .upper, mapper: mapper(), engine: e)
        #expect(e.drawings.count == 1)
        #expect(e.canUndoDrawing == true)
        let hlineID = e.drawings[0].id

        // 切折线开始画制
        e.beginDrawingSession(tool: .polyline)
        e.drawingSession.addAnchor(DrawingAnchor(period: p, candleIndex: 10, price: 11), panel: .upper)
        e.drawingSession.addAnchor(DrawingAnchor(period: p, candleIndex: 20, price: 15), panel: .upper)
        e.drawingSession.addAnchor(DrawingAnchor(period: p, candleIndex: 30, price: 12), panel: .upper)

        // 锚点级回退/前进不影响主栈与已落盘水平线
        #expect(DrawingEditRouter.undoPolylineAnchor(engine: e) == true)
        #expect(e.drawings.map(\.id) == [hlineID])
        #expect(e.canUndoDrawing == true)
        #expect(e.canRedoDrawing == false)

        #expect(DrawingEditRouter.redoPolylineAnchor(engine: e) == true)
        #expect(DrawingEditRouter.finishPolylineDraft(engine: e) == true)
        #expect(e.drawings.count == 2)
        #expect(!DrawingEditRouter.canUndoPolylineAnchor(engine: e))
        #expect(!DrawingEditRouter.canRedoPolylineAnchor(engine: e))

        // 主栈单步撤销整条折线（非逐锚撤销），水平线保持不动
        #expect(DrawingEditRouter.undo(engine: e) == true)
        #expect(e.drawings.map(\.id) == [hlineID])
        #expect(DrawingEditRouter.redo(engine: e) == true)
        #expect(e.drawings.count == 2)
    }

    @Test("N11 & Q14: 折线 renderableLineSubType 全放行、uiLineSubTypeEnabled 与 uiLabelModeEnabled 全灰、normalizedLabelMode 归 hidden")
    func n11_q14_polylineStyleAvailabilityMatrix() {
        for sub in LineSubType.allCases {
            #expect(DrawingStyleAvailability.isRenderableSubType(sub, toolType: .polyline) == true)
            #expect(DrawingStyleAvailability.uiLineSubTypeEnabled(sub, toolType: .polyline) == false)
            for mode in LabelMode.allCases {
                #expect(DrawingStyleAvailability.uiLabelModeEnabled(mode, lineSubType: sub, toolType: .polyline) == false)
                #expect(DrawingStyleAvailability.normalizedLabelMode(current: mode, lineSubType: sub, toolType: .polyline) == .hidden)
            }
        }
        #expect(DrawingStyleAvailability.hasAnyEnabledLabelMode(for: .polyline) == false)
        #expect(DrawingStyleAvailability.isEditableToolType(.polyline) == true)

        // Q14：即便 defaultStyle.lineSubType == .ray（水平线切过来的），折线落线仍成功（projected/withStyle 放行）
        let e = engineInPolylineDraw()
        var s = DrawingDefaultStyle()
        s.lineSubType = .ray
        s.labelMode = .left
        e.drawingSession.setDefaultStyle(s)
        let p = e.upperPanel.period
        e.drawingSession.addAnchor(DrawingAnchor(period: p, candleIndex: 5, price: 12), panel: .upper)
        e.drawingSession.addAnchor(DrawingAnchor(period: p, candleIndex: 15, price: 16), panel: .upper)
        #expect(DrawingEditRouter.finishPolylineDraft(engine: e) == true)
        #expect(e.drawings.count == 1)
        #expect(e.drawings[0].toolType == .polyline)
        #expect(e.drawings[0].labelMode == .hidden)
    }

    @Test("周期不变量(engineMultiPeriod + .toSmaller)：画制中及 Q4 零锚态切周期丢草稿退回常规底栏且保留 .polyline 工具")
    func periodSwitchDiscardsPolylineDraftEvenAtZeroAnchors() {
        let (e, _) = TrainingEngineInteractionTests.engineMultiPeriod()
        e.recordRenderBounds(CGRect(x: 0, y: 0, width: 320, height: 480), panel: .upper)
        e.recordRenderBounds(CGRect(x: 0, y: 0, width: 320, height: 480), panel: .lower)
        e.beginDrawingSession(tool: .polyline)
        let oldPeriod = e.upperPanel.period

        // 1) 非空 pending 锚时切周期
        e.drawingSession.addAnchor(DrawingAnchor(period: oldPeriod, candleIndex: 1, price: 10), panel: .upper)
        #expect(e.drawingSession.isPolylineDraftActive == true)
        e.switchPeriodCombo(direction: .toSmaller)
        #expect(e.upperPanel.period != oldPeriod)
        #expect(!e.drawingSession.isPolylineDraftActive)
        #expect(e.drawingSession.pendingAnchors.isEmpty)
        #expect(e.drawingSession.pendingRedoAnchors.isEmpty)
        #expect(e.drawingSession.pendingAnchorPanel == nil)
        #expect(e.drawingSession.drawingModeActive == true)
        #expect(e.drawingSession.activeDrawingTool == .polyline)

        // 2) Q4 零锚态（pendingAnchors 空但 isPolylineDraftActive == true 且 pendingRedoAnchors 非空）切周期
        let midPeriod = e.upperPanel.period
        e.drawingSession.addAnchor(DrawingAnchor(period: midPeriod, candleIndex: 1, price: 10), panel: .upper)
        #expect(DrawingEditRouter.undoPolylineAnchor(engine: e) == true)
        #expect(e.drawingSession.pendingAnchors.isEmpty)
        #expect(e.drawingSession.isPolylineDraftActive == true)
        #expect(!e.drawingSession.pendingRedoAnchors.isEmpty)

        e.switchPeriodCombo(direction: .toLarger)
        #expect(e.upperPanel.period == oldPeriod)
        #expect(!e.drawingSession.isPolylineDraftActive)
        #expect(e.drawingSession.pendingRedoAnchors.isEmpty)
        #expect(e.drawingSession.pendingAnchorPanel == nil)
        #expect(e.drawingSession.drawingModeActive == true)
        #expect(e.drawingSession.activeDrawingTool == .polyline)
    }

    @Test("退出画线/切工具/切选择态/跨面板落锚：草稿与前进栈状态边界")
    func lifecycleAndCrossPanelClearDraftCleanly() {
        let e = engineInPolylineDraw()
        let up = e.upperPanel.period
        let lp = e.lowerPanel.period

        // 跨面板落锚丢上一次草稿与前进栈，并在新面板起新草稿
        e.drawingSession.addAnchor(DrawingAnchor(period: up, candleIndex: 5, price: 12), panel: .upper)
        e.drawingSession.addAnchor(DrawingAnchor(period: up, candleIndex: 15, price: 14), panel: .upper)
        #expect(DrawingEditRouter.undoPolylineAnchor(engine: e) == true)
        e.drawingSession.addAnchor(DrawingAnchor(period: lp, candleIndex: 10, price: 11), panel: .lower)
        #expect(e.drawingSession.pendingAnchorPanel == .lower)
        #expect(e.drawingSession.pendingAnchors.count == 1)
        #expect(e.drawingSession.pendingRedoAnchors.isEmpty)
        #expect(e.drawingSession.isPolylineDraftActive == true)

        // 切到选择态清草稿
        e.drawingSession.setMode(.select)
        #expect(!e.drawingSession.isPolylineDraftActive)
        #expect(e.drawingSession.pendingAnchors.isEmpty)
        #expect(e.drawingSession.pendingRedoAnchors.isEmpty)

        // 重回画线 -> 切工具清空草稿
        e.beginDrawingSession(tool: .polyline)
        e.drawingSession.addAnchor(DrawingAnchor(period: up, candleIndex: 5, price: 12), panel: .upper)
        e.beginDrawingSession(tool: .trend)
        #expect(!e.drawingSession.isPolylineDraftActive)
        #expect(e.drawingSession.pendingAnchors.isEmpty)

        // 退出画线清空草稿
        e.beginDrawingSession(tool: .polyline)
        e.drawingSession.addAnchor(DrawingAnchor(period: up, candleIndex: 5, price: 12), panel: .upper)
        e.endDrawingSessionIfActive()
        #expect(!e.drawingSession.isPolylineDraftActive)
        #expect(e.drawingSession.pendingAnchors.isEmpty)
        #expect(e.drawingSession.pendingRedoAnchors.isEmpty)
    }

    @Test("P5：复盘模式(.review) finishPolylineDraft 返回 true、写入 reviewDrawings 并按 continuousDrawingEnabled 以 .review 层自动选中")
    func reviewModeFinishPolylineDraftReturnsTrueAndNeverSelects() {
        let e = TrainingEngine.preview(mode: .review)
        #expect(e.flow.mode == .review)
        e.beginDrawingSession(tool: .polyline)
        e.drawingSession.setViewportMapper(mapper(), panel: .upper)
        let p = e.upperPanel.period
        let a0 = DrawingAnchor(period: p, candleIndex: 5, price: 12)
        let a1 = DrawingAnchor(period: p, candleIndex: 15, price: 16)
        e.drawingSession.addAnchor(a0, panel: .upper)
        e.drawingSession.addAnchor(a1, panel: .upper)

        let beforeReviewCount = e.reviewDrawings.count
        let beforeDrawingsCount = e.drawings.count
        #expect(DrawingEditRouter.finishPolylineDraft(engine: e) == true)
        #expect(e.reviewDrawings.count == beforeReviewCount + 1)
        #expect(e.reviewDrawings.last?.toolType == .polyline)
        #expect(e.reviewDrawings.last?.anchors == [a0, a1])
        #expect(e.drawings.count == beforeDrawingsCount)
        #expect(!e.drawingSession.isPolylineDraftActive)
        #expect(e.drawingSession.pendingAnchors.isEmpty)
        #expect(e.drawingSession.selectedDrawingID == e.reviewDrawings.last?.id)
        #expect(e.drawingSession.selectedPanel == .upper)
        #expect(e.drawingSession.selectedLayer == .review)
    }

    @Test("A1.5：continuousDrawingEnabled == false 时 finishPolylineDraft 提交选中并切入 .select，cancelPolylineDraft 仍留 .draw")
    func singleShotFinishPolylineDraftTransitionsToSelectWhileCancelStaysDraw() {
        let e = engineInPolylineDraw()
        #expect(DrawingEditRouter.setContinuousDrawingEnabled(false, engine: e) == true)
        let p = e.upperPanel.period

        e.drawingSession.addAnchor(DrawingAnchor(period: p, candleIndex: 5, price: 12), panel: .upper)
        e.drawingSession.addAnchor(DrawingAnchor(period: p, candleIndex: 15, price: 16), panel: .upper)
        DrawingEditRouter.cancelPolylineDraft(engine: e)
        #expect(e.drawings.isEmpty)
        #expect(e.drawingSession.mode == .draw)
        #expect(e.drawingSession.activeDrawingTool == .polyline)

        e.drawingSession.addAnchor(DrawingAnchor(period: p, candleIndex: 5, price: 12), panel: .upper)
        e.drawingSession.addAnchor(DrawingAnchor(period: p, candleIndex: 15, price: 16), panel: .upper)
        #expect(DrawingEditRouter.finishPolylineDraft(engine: e) == true)

        #expect(e.drawings.count == 1)
        #expect(e.drawingSession.selectedDrawingID == e.drawings[0].id)
        #expect(e.drawingSession.selectedPanel == .upper)
        #expect(!e.drawingSession.isPolylineDraftActive)
        #expect(e.drawingSession.mode == .select)
    }

    @Test("R2：hasUnfinishedDraft 与 canFinishUnfinishedDraftForPeriodSwitch 精确区分 0/1/2+ 折线草稿")
    func unfinishedDraftAndFinishForPeriodSwitchPredicates() {
        let e = engineInPolylineDraw()
        let p = e.upperPanel.period

        // 尚未落锚（草稿未激活）：false
        #expect(DrawingEditRouter.hasUnfinishedDraft(engine: e) == false)
        #expect(DrawingEditRouter.canFinishUnfinishedDraftForPeriodSwitch(engine: e) == false)

        // 1 个落锚：有未完成草稿，仍不足 2 点，不可「完成并切换」
        e.drawingSession.addAnchor(DrawingAnchor(period: p, candleIndex: 5, price: 12), panel: .upper)
        #expect(DrawingEditRouter.hasUnfinishedDraft(engine: e) == true)
        #expect(DrawingEditRouter.canFinishUnfinishedDraftForPeriodSwitch(engine: e) == false)

        // Q4=1A 撤销回 0 锚但草稿仍活跃：仍属未完成草稿，但不可「完成并切换」
        #expect(DrawingEditRouter.undoPolylineAnchor(engine: e) == true)
        #expect(e.drawingSession.pendingAnchors.isEmpty)
        #expect(e.drawingSession.isPolylineDraftActive == true)
        #expect(DrawingEditRouter.hasUnfinishedDraft(engine: e) == true)
        #expect(DrawingEditRouter.canFinishUnfinishedDraftForPeriodSwitch(engine: e) == false)

        // 重新落满 2 个锚点：可「完成并切换」
        e.drawingSession.addAnchor(DrawingAnchor(period: p, candleIndex: 5, price: 12), panel: .upper)
        e.drawingSession.addAnchor(DrawingAnchor(period: p, candleIndex: 15, price: 16), panel: .upper)
        #expect(DrawingEditRouter.hasUnfinishedDraft(engine: e) == true)
        #expect(DrawingEditRouter.canFinishUnfinishedDraftForPeriodSwitch(engine: e) == true)

        // 退出画线模式后立即为 false
        e.toggleDrawingMode()
        #expect(DrawingEditRouter.hasUnfinishedDraft(engine: e) == false)
        #expect(DrawingEditRouter.canFinishUnfinishedDraftForPeriodSwitch(engine: e) == false)
    }
}
