// ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/ReviewDrawingEditRouterTests.swift
import Testing
import CoreGraphics
@testable import KlineTrainerContracts

@Suite("P5 D213: DrawingEditRouter 双层权限路由、隐藏/显示撤销与复盘编辑")
@MainActor
struct ReviewDrawingEditRouterTests {

    private func mapper(priceMin: Double = 0, priceMax: Double = 100) -> CoordinateMapper {
        CoordinateMapper(
            viewport: ChartViewport(
                startIndex: 0,
                visibleCount: 20,
                pixelShift: 0,
                geometry: ChartGeometry(candleStep: 10, candleWidth: 8, gap: 2),
                priceRange: PriceRange(min: priceMin, max: priceMax),
                mainChartFrame: CGRect(x: 0, y: 0, width: 200, height: 100)
            ),
            displayScale: 2
        )
    }

    private func upperHLine(_ id: DrawingID, price: Double = 50, locked: Bool = false, period: Period = .m60) -> DrawingObject {
        DrawingObject(
            id: id,
            toolType: .horizontal,
            anchors: [DrawingAnchor(period: period, candleIndex: 2, price: price)],
            isExtended: false,
            panelPosition: 0,
            revealTick: 0,
            period: period,
            lineSubType: .straight,
            lineStyle: .solid,
            thickness: 1,
            colorToken: .orange,
            labelMode: .right,
            locked: locked
        )
    }

    private func makeReviewEngine(continuous: Bool = true) -> TrainingEngine {
        let e = TrainingEngine.preview(mode: .review)
        e.drawingSession.setContinuousDrawingEnabled(continuous)
        e.toggleDrawingMode()
        e.drawingSession.setViewportMapper(mapper(), panel: .upper)
        return e
    }

    @Test("D213: .original 层只读门控（禁节点/禁改字/禁样式/禁锁/禁删/禁拖，仅允许隐藏与撤销恢复）")
    func selectOriginalIsStrictlyReadOnlyAndAllowsHideUndo() {
        let e = makeReviewEngine()
        let m = mapper()
        let origLine = upperHLine("O1", price: 50, period: e.upperPanel.period)
        let origText = DrawingObject(
            id: "OT1",
            toolType: .text,
            anchors: [DrawingAnchor(period: e.upperPanel.period, candleIndex: 5, price: 25)],
            isExtended: false,
            panelPosition: 0,
            revealTick: 0,
            period: e.upperPanel.period,
            text: "原训练文字",
            fontSize: 14,
            textColorToken: .orange,
            textForm: .borderTransparent,
            tailAnchor: DrawingAnchor(period: e.upperPanel.period, candleIndex: 7, price: 30)
        )
        e.injectDrawingsForTesting([origLine, origText])
        e.drawingSession.setMode(.select)

        // 先选原文字：禁止进入内联改字、节点也不可选中
        let textPoint = CGPoint(x: m.indexToX(5), y: m.priceToY(25))
        DrawingEditRouter.handleSelectTap(point: textPoint, panel: .upper, mapper: m, engine: e)
        #expect(e.drawingSession.selectedDrawingID == "OT1")
        #expect(e.drawingSession.selectedLayer == .original)
        #expect(e.drawingSession.activeTextEdit == nil)
        let tailPoint = CGPoint(x: m.indexToX(7), y: m.priceToY(30))
        DrawingEditRouter.handleSelectTap(point: tailPoint, panel: .upper, mapper: m, engine: e)
        #expect(e.drawingSession.selectedNodeIndex == nil)

        // 改选原水平线
        let linePoint = CGPoint(x: 60, y: m.priceToY(50))
        DrawingEditRouter.handleSelectTap(point: linePoint, panel: .upper, mapper: m, engine: e)
        #expect(e.drawingSession.selectedDrawingID == "O1")
        #expect(e.drawingSession.selectedLayer == .original)
        #expect(DrawingEditRouter.isReadOnlySelection(engine: e) == true)
        #expect(DrawingEditRouter.typeButtonEnabled(engine: e) == false)
        #expect(DrawingEditRouter.lockButtonEnabled(engine: e) == false)
        #expect(DrawingEditRouter.deleteButtonEnabled(engine: e) == false)
        #expect(DrawingEditRouter.canEditStyle(engine: e) == false)
        #expect(DrawingEditRouter.canDelete(engine: e) == false)
        #expect(DrawingEditRouter.canToggleLock(engine: e) == false)
        #expect(DrawingEditRouter.nodeDragPreconditions(engine: e, panel: .upper, point: linePoint) == false)
        #expect(DrawingEditRouter.hideButtonEnabled(engine: e) == true)
        #expect(DrawingEditRouter.hideButtonShowsUnhide(engine: e) == false)
        #expect(DrawingEditRouter.bulkHideMenuEnabled(engine: e) == true)

        DrawingEditRouter.applyPanelStyleMutation({ $0.thickness = 4; $0.colorToken = .blue }, engine: e)
        DrawingEditRouter.applyPanelTextStyleMutation({ $0.fontSize = 20 }, engine: e)
        #expect(e.drawings.first(where: { $0.id == "O1" })?.thickness == 1)
        #expect(e.drawings.first(where: { $0.id == "OT1" })?.fontSize == 14)

        // 单条隐藏：写入 loadedReviewHiddenIds、递增 reviewDrawingsRevision、自动清理失效选中，并可撤销恢复
        let revBefore = e.reviewDrawingsRevision
        #expect(DrawingEditRouter.toggleHideSelectedOriginal(engine: e) == true)
        #expect(e.loadedReviewHiddenIds == ["O1"])
        #expect(e.reviewDrawingsRevision == revBefore + 1)
        #expect(e.drawingSession.selectedDrawingID == nil)
        #expect(e.drawingSession.selectedLayer == nil)

        // 无选中时底栏可用性
        #expect(DrawingEditRouter.typeButtonEnabled(engine: e) == true)
        #expect(DrawingEditRouter.lockButtonEnabled(engine: e) == false)
        #expect(DrawingEditRouter.deleteButtonEnabled(engine: e) == false)
        #expect(DrawingEditRouter.hideButtonEnabled(engine: e) == false)
        #expect(DrawingEditRouter.bulkHideMenuEnabled(engine: e) == true)

        // 撤销恢复显示（D37 不自动重新选中）
        #expect(DrawingEditRouter.undo(engine: e) == true)
        #expect(e.loadedReviewHiddenIds.isEmpty)
        #expect(e.reviewDrawingsRevision == revBefore + 2)
    }

    @Test("D213/D17: 全部显示临时显出隐藏原线 → 选中显示『显示』并持久移除 hiddenIds；关闭全部显示清孤儿选中")
    func bulkRevealAndSingleUnhideLifecycle() {
        let e = makeReviewEngine()
        let m = mapper()
        let o1 = upperHLine("O1", price: 50, period: e.upperPanel.period)
        let r1 = upperHLine("R1", price: 20, period: e.upperPanel.period)
        e.injectDrawingsForTesting([o1])
        #expect(e.appendReviewDrawing(r1) == true)
        #expect(e.setReviewOriginalHidden("O1", hidden: true, recordUndo: false) == true)
        e.drawingSession.setMode(.select)

        // 未开启全部显示时点 O1 位置命不中
        let pO1 = CGPoint(x: 60, y: m.priceToY(50))
        DrawingEditRouter.handleSelectTap(point: pO1, panel: .upper, mapper: m, engine: e)
        #expect(e.drawingSession.selectedDrawingID == nil)

        // UI-only 全部显示不脏化 hiddenIds 与 revision
        let revBefore = e.reviewDrawingsRevision
        DrawingEditRouter.setRevealingHiddenOriginals(true, engine: e)
        #expect(e.drawingSession.revealingHiddenOriginals == true)
        #expect(e.loadedReviewHiddenIds == ["O1"])
        #expect(e.reviewDrawingsRevision == revBefore)

        // 点中临时显出的隐藏原线 → hideButtonShowsUnhide == true
        DrawingEditRouter.handleSelectTap(point: pO1, panel: .upper, mapper: m, engine: e)
        #expect(e.drawingSession.selectedDrawingID == "O1")
        #expect(e.drawingSession.selectedLayer == .original)
        #expect(DrawingEditRouter.hideButtonEnabled(engine: e) == true)
        #expect(DrawingEditRouter.hideButtonShowsUnhide(engine: e) == true)

        // 点底栏「显示」→ 持久从 hiddenIds 移除、保持 revealingHiddenOriginals 与选中（按钮文案切回「隐藏」），可 undo/redo
        #expect(DrawingEditRouter.toggleHideSelectedOriginal(engine: e) == true)
        #expect(e.loadedReviewHiddenIds.isEmpty)
        #expect(e.drawingSession.revealingHiddenOriginals == true)
        #expect(e.drawingSession.selectedDrawingID == "O1")
        #expect(DrawingEditRouter.hideButtonShowsUnhide(engine: e) == false)
        #expect(e.reviewDrawingsRevision == revBefore + 1)

        #expect(DrawingEditRouter.undo(engine: e) == true)
        #expect(e.loadedReviewHiddenIds == ["O1"])
        #expect(DrawingEditRouter.hideButtonShowsUnhide(engine: e) == true)
        #expect(DrawingEditRouter.redo(engine: e) == true)
        #expect(e.loadedReviewHiddenIds.isEmpty)

        // 回到隐藏态：重新隐藏 O1 并保持选中，然后关闭全部显示 → O1 孤儿选中被清，但 R1 选中保留
        #expect(DrawingEditRouter.toggleHideSelectedOriginal(engine: e) == true)
        DrawingEditRouter.handleSelectTap(point: pO1, panel: .upper, mapper: m, engine: e)
        #expect(e.drawingSession.selectedDrawingID == "O1")
        DrawingEditRouter.setRevealingHiddenOriginals(false, engine: e)
        #expect(e.drawingSession.revealingHiddenOriginals == false)
        #expect(e.drawingSession.selectedDrawingID == nil)

        // 选中 .review 线时关闭全部显示不误清 .review 选中
        DrawingEditRouter.setRevealingHiddenOriginals(true, engine: e)
        DrawingEditRouter.handleSelectTap(point: CGPoint(x: 60, y: m.priceToY(20)), panel: .upper, mapper: m, engine: e)
        #expect(e.drawingSession.selectedDrawingID == "R1")
        #expect(e.drawingSession.selectedLayer == .review)
        DrawingEditRouter.setRevealingHiddenOriginals(false, engine: e)
        #expect(e.drawingSession.selectedDrawingID == "R1")
    }

    @Test("D213: .review 层选中可改样式/锁/删整条/删折线单节点/拖节点前置/内联文字编辑，且 hide 禁用")
    func reviewLayerSupportsFullEditDeleteAndUndo() {
        let e = makeReviewEngine()
        let m = mapper()
        let poly = DrawingObject(
            id: "RPOLY",
            toolType: .polyline,
            anchors: [
                DrawingAnchor(period: e.upperPanel.period, candleIndex: 2, price: 20),
                DrawingAnchor(period: e.upperPanel.period, candleIndex: 6, price: 60),
                DrawingAnchor(period: e.upperPanel.period, candleIndex: 10, price: 40),
            ],
            isExtended: false,
            panelPosition: 0,
            revealTick: 0,
            period: e.upperPanel.period
        )
        let revText = DrawingObject(
            id: "RT1",
            toolType: .text,
            anchors: [DrawingAnchor(period: e.upperPanel.period, candleIndex: 12, price: 75)],
            isExtended: false,
            panelPosition: 0,
            revealTick: 0,
            period: e.upperPanel.period,
            text: "复盘笔记",
            fontSize: 14,
            textColorToken: .blue,
            textForm: .plain
        )
        #expect(e.appendReviewDrawing(poly) == true)
        #expect(e.appendReviewDrawing(revText) == true)
        e.drawingSession.setMode(.select)

        // 点中 .review 文字 → 进入编辑态且允许样式修改
        let pText = CGPoint(x: m.indexToX(12), y: m.priceToY(75))
        DrawingEditRouter.handleSelectTap(point: pText, panel: .upper, mapper: m, engine: e)
        #expect(e.drawingSession.selectedDrawingID == "RT1")
        #expect(e.drawingSession.selectedLayer == .review)
        #expect(e.drawingSession.activeTextEdit != nil)
        #expect(DrawingEditRouter.hideButtonEnabled(engine: e) == false)
        e.drawingSession.updateTextDraft("复盘更新")
        #expect(DrawingEditRouter.commitOrCancelTextEdit(engine: e, keepEditingBarOpen: true) == true)
        #expect(e.reviewDrawings.first(where: { $0.id == "RT1" })?.text == "复盘更新")
        #expect(e.drawingSession.activeTextEdit != nil)
        e.drawingSession.updateTextDraft("复盘终稿")
        #expect(DrawingEditRouter.commitOrCancelTextEdit(engine: e, keepEditingBarOpen: false) == true)
        #expect(e.reviewDrawings.first(where: { $0.id == "RT1" })?.text == "复盘终稿")
        #expect(e.drawingSession.activeTextEdit == nil)

        // 点中 3 锚折线 → 改样式、锁/解锁、删单节点、删整条 + 撤销
        let pPolySeg = CGPoint(x: (m.indexToX(2) + m.indexToX(6)) / 2, y: (m.priceToY(20) + m.priceToY(60)) / 2)
        DrawingEditRouter.handleSelectTap(point: pPolySeg, panel: .upper, mapper: m, engine: e)
        #expect(e.drawingSession.selectedDrawingID == "RPOLY")
        #expect(e.drawingSession.selectedLayer == .review)
        #expect(DrawingEditRouter.typeButtonEnabled(engine: e) == true)
        #expect(DrawingEditRouter.lockButtonEnabled(engine: e) == true)
        #expect(DrawingEditRouter.deleteButtonEnabled(engine: e) == true)

        let pNode1 = CGPoint(x: m.indexToX(6), y: m.priceToY(60))
        #expect(DrawingEditRouter.nodeDragPreconditions(engine: e, panel: .upper, point: pNode1) == true)
        DrawingEditRouter.handleSelectTap(point: pNode1, panel: .upper, mapper: m, engine: e)
        #expect(e.drawingSession.selectedNodeIndex == 1)
        #expect(DrawingEditRouter.shouldOfferSingleNodeDelete(engine: e) == true)

        // 锁定后禁删禁改样式，解锁后恢复并删单节点
        #expect(DrawingEditRouter.toggleLockSelected(engine: e) == true)
        #expect(DrawingEditRouter.deleteButtonEnabled(engine: e) == false)
        DrawingEditRouter.applyPanelStyleMutation({ $0.thickness = 5 }, engine: e)
        #expect(e.reviewDrawings.first(where: { $0.id == "RPOLY" })?.thickness == 1)
        #expect(DrawingEditRouter.toggleLockSelected(engine: e) == true)
        DrawingEditRouter.applyPanelStyleMutation({ $0.thickness = 5 }, engine: e)
        #expect(e.reviewDrawings.first(where: { $0.id == "RPOLY" })?.thickness == 5)

        let revBeforeNodeDelete = e.reviewDrawingsRevision
        #expect(DrawingEditRouter.deleteSelectedNode(engine: e) == true)
        #expect(e.reviewDrawings.first(where: { $0.id == "RPOLY" })?.anchors.count == 2)
        #expect(e.reviewDrawingsRevision == revBeforeNodeDelete + 1)

        // L12 单步撤销/重做恢复被删节点
        #expect(DrawingEditRouter.undo(engine: e) == true)
        #expect(e.reviewDrawings.first(where: { $0.id == "RPOLY" })?.anchors.count == 3)
        #expect(DrawingEditRouter.redo(engine: e) == true)
        #expect(e.reviewDrawings.first(where: { $0.id == "RPOLY" })?.anchors.count == 2)

        // 再删整条 + 单步 undo 恢复整条
        #expect(DrawingEditRouter.deleteSelected(engine: e) == true)
        #expect(e.reviewDrawings.contains(where: { $0.id == "RPOLY" }) == false)
        #expect(DrawingEditRouter.undo(engine: e) == true)
        #expect(e.reviewDrawings.first(where: { $0.id == "RPOLY" })?.anchors.count == 2)
    }

    @Test("D213 & D16: 复盘 routeAndSelect / 新建文本提交授予 .review 选中；与原训练线同 ID 碰撞被拒且不选中")
    func reviewCommitAutoSelectsReviewLayerAndRejectsOriginalIdCollision() {
        let e = makeReviewEngine()
        let p = e.upperPanel.period
        let orig = upperHLine("COLLIDE", price: 40, period: p)
        e.injectDrawingsForTesting([orig])

        // 同 ID 提交被 D16 拒，选中维持 nil
        let dupReview = upperHLine("COLLIDE", price: 60, period: p)
        DrawingEditRouter.routeAndSelect(dupReview, panel: .upper, engine: e)
        #expect(e.reviewDrawings.isEmpty)
        #expect(e.drawingSession.selectedDrawingID == nil)
        #expect(e.drawingSession.selectedLayer == nil)

        // 正常提交自动选中为 .review
        let fresh = upperHLine("NEW_REV", price: 55, period: p)
        DrawingEditRouter.routeAndSelect(fresh, panel: .upper, engine: e)
        #expect(e.reviewDrawings.count == 1)
        #expect(e.drawingSession.selectedDrawingID == "NEW_REV")
        #expect(e.drawingSession.selectedLayer == .review)

        // 复盘新建文字定稿
        e.drawingSession.beginTextCreation(
            panel: .upper,
            anchor: DrawingAnchor(period: p, candleIndex: 8, price: 35),
            tailAnchor: nil,
            style: DrawingTextDefaultStyle()
        )
        e.drawingSession.updateTextDraft("新建复盘文字")
        #expect(DrawingEditRouter.commitOrCancelTextEdit(engine: e, keepEditingBarOpen: false) == true)
        #expect(e.reviewDrawings.count == 2)
        #expect(e.drawingSession.selectedLayer == .review)
        #expect(e.drawingSession.selectedDrawingID == e.reviewDrawings.last?.id)
    }

    @Test("P5.1: 一键隐藏/恢复全部原线菜单权限矩阵、自动关虚影、跨周期全藏与单步撤销还原单条隐藏子集")
    func bulkHideAndRestoreMenuMatrixLifecycle() {
        let e = makeReviewEngine()
        let m = mapper()
        let p = e.upperPanel.period

        // 1. 本局无原训练线：三项均禁用，且开启虚影保护早退
        #expect(DrawingEditRouter.bulkHideMenuEnabled(engine: e) == true)
        #expect(DrawingEditRouter.hideAllOriginalsEnabled(engine: e) == false)
        #expect(DrawingEditRouter.restoreAllOriginalsEnabled(engine: e) == false)
        #expect(DrawingEditRouter.revealHiddenOriginalsEnabled(engine: e) == false)
        DrawingEditRouter.setRevealingHiddenOriginals(true, engine: e)
        #expect(e.drawingSession.revealingHiddenOriginals == false)
        #expect(DrawingEditRouter.hideAllReviewOriginals(engine: e) == false)
        #expect(DrawingEditRouter.restoreAllReviewOriginals(engine: e) == false)

        // 2. 跨周期原训练线 + 1 条复盘线 + 单条隐藏 O_UPPER
        let oUpper = upperHLine("O_UPPER", price: 50, period: p)
        let oOtherPeriod = upperHLine("O_DAILY", price: 70, period: .daily)
        let rLine = upperHLine("R_KEEP", price: 25, period: p)
        e.injectDrawingsForTesting([oUpper, oOtherPeriod])
        e.setReviewDrawingsForTesting([rLine])
        e.drawingSession.setMode(.select)
        #expect(DrawingEditRouter.hideAllOriginalsEnabled(engine: e) == true)
        #expect(DrawingEditRouter.restoreAllOriginalsEnabled(engine: e) == false)
        #expect(DrawingEditRouter.revealHiddenOriginalsEnabled(engine: e) == false)
        #expect(e.setReviewOriginalHidden("O_UPPER", hidden: true, recordUndo: false) == true)

        let revBeforeReveal = e.reviewDrawingsRevision
        DrawingEditRouter.setRevealingHiddenOriginals(true, engine: e)
        #expect(e.drawingSession.revealingHiddenOriginals == true)
        #expect(e.loadedReviewHiddenIds == ["O_UPPER"])
        #expect(e.reviewDrawingsRevision == revBeforeReveal)
        #expect(e.canUndoDrawing == false)

        // 3. 选中虚影 O_UPPER 后全藏：自动关闭虚影 + 清孤儿选中 + 单步撤销还原 ["O_UPPER"]
        DrawingEditRouter.handleSelectTap(point: CGPoint(x: 60, y: m.priceToY(50)), panel: .upper, mapper: m, engine: e)
        #expect(e.drawingSession.selectedLayer == .original)
        #expect(DrawingEditRouter.hideAllReviewOriginals(engine: e) == true)
        #expect(e.loadedReviewHiddenIds == ["O_UPPER", "O_DAILY"])
        #expect(e.drawingSession.revealingHiddenOriginals == false)
        #expect(e.drawingSession.selectedDrawingID == nil)
        #expect(DrawingEditRouter.hideAllOriginalsEnabled(engine: e) == false)
        #expect(DrawingEditRouter.restoreAllOriginalsEnabled(engine: e) == true)
        #expect(DrawingEditRouter.revealHiddenOriginalsEnabled(engine: e) == true)
        #expect(DrawingEditRouter.undo(engine: e) == true)
        #expect(e.loadedReviewHiddenIds == ["O_UPPER"])
        #expect(DrawingEditRouter.redo(engine: e) == true)
        #expect(e.loadedReviewHiddenIds == ["O_UPPER", "O_DAILY"])

        // 4. 选中 .review 线 + 开虚影 → 恢复全部原线：清空 hiddenIds、自动关虚影、保留 .review 选中
        DrawingEditRouter.setRevealingHiddenOriginals(true, engine: e)
        DrawingEditRouter.handleSelectTap(point: CGPoint(x: 60, y: m.priceToY(25)), panel: .upper, mapper: m, engine: e)
        #expect(DrawingEditRouter.restoreAllReviewOriginals(engine: e) == true)
        #expect(e.loadedReviewHiddenIds.isEmpty)
        #expect(e.drawingSession.revealingHiddenOriginals == false)
        #expect(e.drawingSession.selectedDrawingID == "R_KEEP")
        #expect(DrawingEditRouter.undo(engine: e) == true)
        #expect(e.loadedReviewHiddenIds == ["O_UPPER", "O_DAILY"])
        #expect(DrawingEditRouter.redo(engine: e) == true)
        #expect(e.loadedReviewHiddenIds.isEmpty)

        // 5. 拖动期间全部门禁禁用且动作返回 false
        e.drawingSession.beginNodeDrag(.init(panel: .upper, drawingID: "R_KEEP", anchorIndex: 0, grabPoint: .zero),
                                       payload: .single(rLine.anchors[0]))
        #expect(!DrawingEditRouter.hideAllOriginalsEnabled(engine: e)
                && !DrawingEditRouter.restoreAllOriginalsEnabled(engine: e)
                && !DrawingEditRouter.revealHiddenOriginalsEnabled(engine: e))
        #expect(!DrawingEditRouter.hideAllReviewOriginals(engine: e) && !DrawingEditRouter.restoreAllReviewOriginals(engine: e))
        e.drawingSession.endNodeDrag()
    }
}
