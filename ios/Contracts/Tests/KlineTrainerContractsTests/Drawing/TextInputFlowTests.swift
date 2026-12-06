// ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/TextInputFlowTests.swift
import CoreGraphics
import Testing
@testable import KlineTrainerContracts

@MainActor
@Suite("P3：文字输入闭环（Q1 创建/清空回退、重编辑单击、切工具/切周期 D31、空 mapper、D19 复盘隔离）")
struct TextInputFlowTests {

    private func mapper() -> CoordinateMapper {
        CoordinateMapper(
            viewport: ChartViewport(
                startIndex: 0, visibleCount: 20, pixelShift: 0,
                geometry: ChartGeometry(candleStep: 10, candleWidth: 7, gap: 3),
                priceRange: PriceRange(min: 0, max: 100),
                mainChartFrame: CGRect(x: 0, y: 0, width: 200, height: 100)
            ),
            displayScale: 2
        )
    }

    @Test("Q1 新建态：纯空白取消不入库且清选中；非空提交入库、保文字样式且自动选中")
    func creationEmptyCancelsAndNonEmptyCommitsAndSelects() throws {
        let e = TrainingEngine.preview()
        let m = mapper()
        let p = e.upperPanel.period
        e.toggleDrawingMode()
        e.drawingSession.activate(tool: .text)
        e.drawingSession.setViewportMapper(m, panel: .upper)
        e.drawingSession.setTextDefaultStyle(
            DrawingTextDefaultStyle(fontSize: 16, textColorToken: .cyan, textForm: .borderFilled)
        )

        // ① 空白提交取消，不入库、无撤销记录、清空选中
        let anchor = DrawingAnchor(period: p, candleIndex: 5, price: 60)
        e.drawingSession.beginTextCreation(
            panel: .upper, anchor: anchor,
            tailAnchor: TextTool.defaultTailAnchor(from: anchor, mapper: m),
            style: e.drawingSession.textDefaultStyle
        )
        e.drawingSession.updateTextDraft("   \n\t ")
        #expect(DrawingEditRouter.commitOrCancelTextEdit(engine: e) == false)
        #expect(e.drawingSession.isTextEditingActive == false)
        #expect(e.drawings.isEmpty)
        #expect(e.drawingSession.selectedDrawingID == nil)

        // ② 非空提交入库且自动选中
        e.drawingSession.beginTextCreation(
            panel: .upper, anchor: anchor,
            tailAnchor: TextTool.defaultTailAnchor(from: anchor, mapper: m),
            style: e.drawingSession.textDefaultStyle
        )
        e.drawingSession.updateTextDraft("趋势突破")
        #expect(DrawingEditRouter.commitOrCancelTextEdit(engine: e) == true)
        #expect(e.drawingSession.isTextEditingActive == false)
        #expect(e.drawings.count == 1)
        let saved = try #require(e.drawings.first)
        #expect(saved.text == "趋势突破")
        #expect(saved.fontSize == 16)
        #expect(saved.textColorToken == .cyan)
        #expect(saved.textForm == .borderFilled)
        #expect(e.drawingSession.selectedDrawingID == saved.id)
        #expect(e.drawingSession.selectedPanel == .upper)
    }

    @Test("Q1 重编辑态：清空或未改动回退零写入；改字提交入撤销栈")
    func editingEmptyOrUnchangedRevertsWhileChangedCommitsUndoable() {
        let e = TrainingEngine.preview()
        let m = mapper()
        let p = e.upperPanel.period
        let obj = DrawingObject(
            id: "T1", toolType: .text,
            anchors: [DrawingAnchor(period: p, candleIndex: 5, price: 50)],
            isExtended: false, panelPosition: 0, revealTick: 0, period: p,
            colorToken: .orange, text: "原标注", fontSize: 14,
            textColorToken: .orange, textForm: .borderTransparent, tailAnchor: nil
        )
        #expect(e.appendDrawing(obj) == true)
        e.toggleDrawingMode()
        e.drawingSession.setMode(.select)
        e.drawingSession.setSelection(id: "T1", panel: .upper)
        e.drawingSession.setViewportMapper(m, panel: .upper)

        // 未改动 -> 零写入
        let rev0 = e.drawingsRevision
        e.drawingSession.beginTextEditing(drawing: obj, panel: .upper, keyboardFocused: false)
        #expect(DrawingEditRouter.commitOrCancelTextEdit(engine: e) == false)
        #expect(e.drawingsRevision == rev0)
        #expect(e.drawings[0].text == "原标注")

        // 清空 -> 回退原文且零写入
        e.drawingSession.beginTextEditing(drawing: obj, panel: .upper, keyboardFocused: false)
        e.drawingSession.updateTextDraft("   ")
        #expect(DrawingEditRouter.commitOrCancelTextEdit(engine: e) == false)
        #expect(e.drawingsRevision == rev0)
        #expect(e.drawings[0].text == "原标注")

        // 改字 -> 落盘 + 可撤销
        e.drawingSession.beginTextEditing(drawing: obj, panel: .upper, keyboardFocused: false)
        e.drawingSession.updateTextDraft("修正标注")
        #expect(DrawingEditRouter.commitOrCancelTextEdit(engine: e) == true)
        #expect(e.drawings[0].text == "修正标注")
        #expect(DrawingEditRouter.undo(engine: e) == true)
        #expect(e.drawings[0].text == "原标注")
    }

    @Test("handleSelectTap：首次选中与再次单击未锁文字气泡均唤起 bottom-bar 编辑态（不强弹键盘）；点线/点空白/锁定退出编辑")
    func handleSelectTapActivatesEditingOnFirstAndRepeatTap() {
        let e = TrainingEngine.preview()
        let m = mapper()
        let p = e.upperPanel.period
        let anchor = DrawingAnchor(period: p, candleIndex: 5, price: 50)
        let txt = DrawingObject(
            id: "T1", toolType: .text, anchors: [anchor],
            isExtended: false, panelPosition: 0, revealTick: 0, period: p,
            colorToken: .orange, text: "点击编辑", fontSize: 14,
            textColorToken: .orange, textForm: .plain, tailAnchor: nil
        )
        let hline = DrawingObject(
            id: "H1", toolType: .horizontal,
            anchors: [DrawingAnchor(period: p, candleIndex: 5, price: 20)],
            isExtended: false, panelPosition: 0, revealTick: 0, period: p
        )
        e.injectDrawingsForTesting([txt, hline])
        e.toggleDrawingMode()
        e.drawingSession.setMode(.select)
        e.drawingSession.setViewportMapper(m, panel: .upper)

        let tapBubble = CGPoint(x: m.indexToX(anchor.candleIndex), y: m.priceToY(anchor.price))
        // ① 首次单击文字气泡：选中 + 进入底部输入框（isKeyboardFocused == false）
        DrawingEditRouter.handleSelectTap(point: tapBubble, panel: .upper, mapper: m, engine: e)
        #expect(e.drawingSession.selectedDrawingID == "T1")
        #expect(e.drawingSession.isTextEditingActive == true)
        #expect(e.drawingSession.activeTextEdit?.isKeyboardFocused == false)

        // 模拟失焦关闭后再二次单击已选气泡本体（非尾巴节点）：再次打开 bottom-bar 编辑态
        e.drawingSession.clearTextEdit()
        DrawingEditRouter.handleSelectTap(point: tapBubble, panel: .upper, mapper: m, engine: e)
        #expect(e.drawingSession.selectedDrawingID == "T1")
        #expect(e.drawingSession.isTextEditingActive == true)
        #expect(e.drawingSession.activeTextEdit?.isKeyboardFocused == false)

        // 点选普通直线：清文字编辑态
        let tapLine = CGPoint(x: m.indexToX(5), y: m.priceToY(20))
        DrawingEditRouter.handleSelectTap(point: tapLine, panel: .upper, mapper: m, engine: e)
        #expect(e.drawingSession.selectedDrawingID == "H1")
        #expect(e.drawingSession.isTextEditingActive == false)

        // 锁定气泡单击仅选中不进编辑态
        #expect(e.setDrawingLocked(id: "T1", locked: true) == true)
        DrawingEditRouter.handleSelectTap(point: tapBubble, panel: .upper, mapper: m, engine: e)
        #expect(e.drawingSession.selectedDrawingID == "T1")
        #expect(e.drawingSession.isTextEditingActive == false)
    }

    @Test("切换工具先定稿提交；switchPeriodCombo 边界 no-op 不清编辑，真切周期在旧坐标系失效前提交并清理")
    func toolSwitchAndPeriodSwitchTimingAndNilMapperAndReviewIsolation() throws {
        let e = TrainingEngine.preview()
        let m = mapper()
        e.recordRenderBounds(CGRect(x: 0, y: 0, width: 320, height: 480), panel: .upper)
        e.recordRenderBounds(CGRect(x: 0, y: 0, width: 320, height: 480), panel: .lower)
        e.beginDrawingSession(tool: .text)
        e.drawingSession.setViewportMapper(m, panel: .upper)

        // ① 切工具自动提交新建草稿
        let a1 = DrawingAnchor(period: e.upperPanel.period, candleIndex: 0, price: 50)
        e.drawingSession.beginTextCreation(panel: .upper, anchor: a1, tailAnchor: nil, style: e.drawingSession.textDefaultStyle)
        e.drawingSession.updateTextDraft("切工具前定稿")
        DrawingEditRouter.selectOrToggleTool(.trend, engine: e)
        #expect(e.drawings.last?.text == "切工具前定稿")
        #expect(e.drawingSession.isTextEditingActive == false)

        // ② 缺 mapper fail-closed
        DrawingEditRouter.selectOrToggleTool(.text, engine: e)
        e.drawingSession.clearViewportMapper(panel: .upper)
        e.drawingSession.beginTextCreation(panel: .upper, anchor: a1, tailAnchor: nil, style: e.drawingSession.textDefaultStyle)
        e.drawingSession.updateTextDraft("无视口草稿")
        #expect(DrawingEditRouter.commitOrCancelTextEdit(engine: e) == false)
        #expect(e.drawingSession.isTextEditingActive == false)
        #expect(e.drawings.count == 1)

        // ③ switchPeriodCombo：多周期引擎测试边界 no-op 与真实切周期
        let (mp, _) = TrainingEngineInteractionTests.engineMultiPeriod()
        mp.recordRenderBounds(CGRect(x: 0, y: 0, width: 320, height: 480), panel: .upper)
        mp.recordRenderBounds(CGRect(x: 0, y: 0, width: 320, height: 480), panel: .lower)
        mp.beginDrawingSession(tool: .text)
        mp.drawingSession.setViewportMapper(m, panel: .upper)
        let oldUpper = mp.upperPanel.period
        // engineMultiPeriod 无 weekly 时 toLarger 属于缺数据 no-op，不得清编辑态
        mp.drawingSession.beginTextCreation(panel: .upper, anchor: DrawingAnchor(period: oldUpper, candleIndex: 0, price: 60), tailAnchor: nil, style: mp.drawingSession.textDefaultStyle)
        mp.drawingSession.updateTextDraft("切周期定稿")
        mp.switchPeriodCombo(direction: .toLarger)
        #expect(mp.upperPanel.period == oldUpper)
        #expect(mp.drawingSession.isTextEditingActive == true)
        #expect(mp.drawingSession.activeTextEdit?.draftText == "切周期定稿")
        // 真切向更小周期（.m60 -> .m15）：必须在旧周期失效前提交草稿到 oldUpper，再保留 .text/.draw 清编辑态
        mp.switchPeriodCombo(direction: .toSmaller)
        #expect(mp.upperPanel.period == .m15)
        #expect(mp.drawingSession.isTextEditingActive == false)
        let periodSaved = try #require(mp.drawings.last(where: { $0.text == "切周期定稿" }))
        #expect(periodSaved.period == oldUpper)
        #expect(mp.drawingSession.activeDrawingTool == .text)
        #expect(mp.drawingSession.mode == .draw)

        // ④ D19 复盘模式隔离
        let reviewEngine = TrainingEngine.preview(mode: .review)
        let rp = reviewEngine.upperPanel.period
        let revText = DrawingObject(
            id: "REV-1", toolType: .text,
            anchors: [DrawingAnchor(period: rp, candleIndex: 0, price: 50)],
            isExtended: false, panelPosition: 0, revealTick: 0, period: rp,
            colorToken: .orange, text: "复盘只读", fontSize: 14,
            textColorToken: .orange, textForm: .plain, tailAnchor: nil
        )
        reviewEngine.injectDrawingsForTesting([revText])
        reviewEngine.drawingSession.setViewportMapper(m, panel: .upper)
        DrawingEditRouter.handleSelectTap(
            point: CGPoint(x: m.indexToX(0), y: m.priceToY(50)),
            panel: .upper, mapper: m, engine: reviewEngine
        )
        #expect(reviewEngine.drawingSession.isTextEditingActive == false)
        reviewEngine.drawingSession.beginTextEditing(drawing: revText, panel: .upper, keyboardFocused: false)
        reviewEngine.drawingSession.updateTextDraft("试图改写")
        #expect(DrawingEditRouter.commitOrCancelTextEdit(engine: reviewEngine) == false)
        #expect(reviewEngine.drawings[0].text == "复盘只读")
    }

    @Test("D191：收起键盘提交非空草稿并保留安静底栏输入态、解锁直拖且渲染尾巴 ◎ 同心圆")
    func keyboardDismissCommitsKeepsBarOpenEnablesDragAndShowsTailRing() throws {
        let e = TrainingEngine.preview()
        let m = mapper()
        let p = e.upperPanel.period
        let bounds = CGRect(x: 0, y: 0, width: 200, height: 100)
        e.recordRenderBounds(bounds, panel: .upper)
        e.recordRenderBounds(bounds, panel: .lower)
        e.beginDrawingSession(tool: .text)
        e.drawingSession.setViewportMapper(m, panel: .upper)

        let anchor = DrawingAnchor(period: p, candleIndex: 5, price: 60)
        let tail = TextTool.defaultTailAnchor(from: anchor, mapper: m)
        e.drawingSession.beginTextCreation(
            panel: .upper,
            anchor: anchor,
            tailAnchor: tail,
            style: DrawingTextDefaultStyle(fontSize: 14, textColorToken: .orange, textForm: .borderTransparent)
        )

        // ① 空白时按键盘完成收起：保持 .creating 底栏不入库
        e.drawingSession.updateTextDraft("   ")
        e.drawingSession.setTextKeyboardFocused(false)
        #expect(DrawingEditRouter.commitOrCancelTextEdit(engine: e, keepEditingBarOpen: true) == false)
        #expect(e.drawings.isEmpty)
        #expect(e.drawingSession.isTextEditingActive == true)

        // ② 非空时收起键盘：入库选中、底栏切入安静 .editing、允许直接拖动且渲染态显示尾巴 ◎ 同心圆
        e.drawingSession.updateTextDraft("键盘完成直拖")
        #expect(DrawingEditRouter.commitOrCancelTextEdit(engine: e, keepEditingBarOpen: true) == true)
        let saved = try #require(e.drawings.first)
        #expect(saved.text == "键盘完成直拖")
        #expect(e.drawingSession.selectedDrawingID == saved.id)
        #expect(e.drawingSession.activeTextEdit?.kind == .editing(drawingID: saved.id, originalText: "键盘完成直拖"))
        #expect(e.drawingSession.activeTextEdit?.isKeyboardFocused == false)
        #expect(DrawingEditRouter.nodeDragPreconditions(engine: e, panel: .upper, point: .zero) == true)
        let drawState = RenderStateBuilder.make(engine: e, panel: .upper, bounds: bounds)
        #expect(drawState.selectedNodeIndex == DrawingNodeGeometry.textTailNodeIndex)

        // ③ 重编辑改字收起键盘：写库并同步 originalText，再点底栏完成零重复写入
        e.drawingSession.setTextKeyboardFocused(true)
        e.drawingSession.updateTextDraft("二次改字")
        e.drawingSession.setTextKeyboardFocused(false)
        #expect(DrawingEditRouter.commitOrCancelTextEdit(engine: e, keepEditingBarOpen: true) == true)
        #expect(e.drawings[0].text == "二次改字")
        #expect(e.drawingSession.activeTextEdit?.kind == .editing(drawingID: saved.id, originalText: "二次改字"))
        let revAfterDismiss = e.drawingsRevision
        #expect(DrawingEditRouter.commitOrCancelTextEdit(engine: e) == false)
        #expect(e.drawingsRevision == revAfterDismiss)
        #expect(e.drawingSession.isTextEditingActive == false)

        // ④ .select 态点中带框与 .plain 气泡：带框常显尾巴 ◎ 同心圆且可直拖，.plain 节点索引为 nil
        e.drawingSession.setMode(.select)
        let tapPt = CGPoint(x: m.indexToX(anchor.candleIndex), y: m.priceToY(anchor.price))
        DrawingEditRouter.handleSelectTap(point: tapPt, panel: .upper, mapper: m, engine: e)
        let selectState = RenderStateBuilder.make(engine: e, panel: .upper, bounds: bounds)
        #expect(selectState.selectedNodeIndex == DrawingNodeGeometry.textTailNodeIndex)
        #expect(DrawingEditRouter.nodeDragPreconditions(engine: e, panel: .upper, point: .zero) == true)

        e.drawingSession.clearTextEdit()
        DrawingEditRouter.applyPanelTextStyleMutation({ $0.textForm = .plain }, engine: e)
        #expect(e.drawings[0].textForm == .plain)
        let plainState = RenderStateBuilder.make(engine: e, panel: .upper, bounds: bounds)
        #expect(plainState.selectedNodeIndex == nil)
    }

    @Test("A1.5：continuousDrawingEnabled == false 时非空文字定稿保持选中并切入 .select（空白取消仍留 .draw）；收起键盘保持安静输入条")
    func singleShotTextCommitTransitionsToSelectAndBlankCancelStaysDraw() throws {
        let e = TrainingEngine.preview()
        let m = mapper()
        let p = e.upperPanel.period
        e.beginDrawingSession(tool: .text)
        e.drawingSession.setViewportMapper(m, panel: .upper)
        #expect(DrawingEditRouter.setContinuousDrawingEnabled(false, engine: e) == true)

        let a1 = DrawingAnchor(period: p, candleIndex: 5, price: 60)
        // ① 空白取消不入库且保留 .draw
        e.drawingSession.beginTextCreation(panel: .upper, anchor: a1, tailAnchor: nil, style: e.drawingSession.textDefaultStyle)
        e.drawingSession.updateTextDraft("   ")
        #expect(DrawingEditRouter.commitOrCancelTextEdit(engine: e) == false)
        #expect(e.drawings.isEmpty)
        #expect(e.drawingSession.mode == .draw)

        // ② 非空点空白定稿（keepEditingBarOpen: false）：选中并切 .select，再点空白直接清选
        e.drawingSession.beginTextCreation(panel: .upper, anchor: a1, tailAnchor: nil, style: e.drawingSession.textDefaultStyle)
        e.drawingSession.updateTextDraft("单次文字")
        #expect(DrawingEditRouter.commitOrCancelTextEdit(engine: e) == true)
        let saved1 = try #require(e.drawings.first)
        #expect(e.drawingSession.selectedDrawingID == saved1.id)
        #expect(e.drawingSession.mode == .select)
        #expect(e.drawingSession.isTextEditingActive == false)

        DrawingEditRouter.handleSelectTap(point: CGPoint(x: m.indexToX(15), y: m.priceToY(10)), panel: .upper, mapper: m, engine: e)
        #expect(e.drawingSession.selectedDrawingID == nil)

        // ③ 收起键盘定稿（keepEditingBarOpen: true）：选中并切 .select，保留安静 .editing 输入条；再点一次关闭输入条后才点空白清选
        DrawingEditRouter.selectOrToggleTool(.text, engine: e)
        let a2 = DrawingAnchor(period: p, candleIndex: 8, price: 40)
        e.drawingSession.beginTextCreation(
            panel: .upper, anchor: a2,
            tailAnchor: TextTool.defaultTailAnchor(from: a2, mapper: m),
            style: e.drawingSession.textDefaultStyle
        )
        e.drawingSession.setTextKeyboardFocused(false)
        e.drawingSession.updateTextDraft("键盘完成单次")
        #expect(DrawingEditRouter.commitOrCancelTextEdit(engine: e, keepEditingBarOpen: true) == true)
        let saved2 = try #require(e.drawings.last)
        #expect(e.drawingSession.selectedDrawingID == saved2.id)
        #expect(e.drawingSession.mode == .select)
        #expect(e.drawingSession.activeTextEdit?.kind == .editing(drawingID: saved2.id, originalText: "键盘完成单次"))
        #expect(DrawingEditRouter.commitOrCancelTextEdit(engine: e) == false)
        #expect(e.drawingSession.isTextEditingActive == false)
        #expect(e.drawingSession.selectedDrawingID == saved2.id)
    }
}
