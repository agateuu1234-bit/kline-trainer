// ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/TextEngineAndSessionTests.swift
import Testing
import Foundation
import CoreGraphics
@testable import KlineTrainerContracts

@MainActor
@Suite("P3：DrawingTextDefaultStyle、TextEditSession、textDefaultDelta 与 3 个原子引擎写入 API")
struct TextEngineAndSessionTests {

    private func makeTextObject(
        id: DrawingID = "T1",
        period: Period = .daily,
        candleIndex: Int = 3,
        price: Double = 10,
        locked: Bool = false,
        text: String = "原始文字",
        fontSize: Int = 14,
        textColorToken: DrawingColorToken = .orange,
        textForm: TextForm = .borderTransparent,
        tailAnchor: DrawingAnchor? = DrawingAnchor(period: .daily, candleIndex: 5, price: 9)
    ) -> DrawingObject {
        DrawingObject(
            id: id,
            toolType: .text,
            anchors: [DrawingAnchor(period: period, candleIndex: candleIndex, price: price)],
            isExtended: false,
            panelPosition: 0,
            revealTick: 0,
            period: period,
            colorToken: textColorToken,
            locked: locked,
            text: text,
            fontSize: fontSize,
            textColorToken: textColorToken,
            textForm: textForm,
            tailAnchor: tailAnchor
        )
    }

    @Test("内存级 DrawingTextDefaultStyle 默认值：14pt / .orange / .borderTransparent，且不污染持久化 DrawingDefaultStyle")
    func defaultTextStyleDefaultsAndIsolation() throws {
        let style = DrawingTextDefaultStyle()
        #expect(style.fontSize == 14)
        #expect(style.textColorToken == .orange)
        #expect(style.textForm == .borderTransparent)
        #expect(DrawingTextDefaultStyle.uiFontSizeRange == 10...28)

        let session = DrawingSession()
        #expect(session.textDefaultStyle == DrawingTextDefaultStyle())

        // 持久化 DrawingDefaultStyle 仍保持 5 个字段，不带 fontSize/textForm
        let encoded = String(decoding: try JSONEncoder().encode(DrawingDefaultStyle()), as: UTF8.self)
        #expect(!encoded.contains("textForm"))
        #expect(!encoded.contains("fontSize"))
    }

    @Test("DrawingSession TextEditSession 状态机、locked 拒收、beginTextCreation 清选中、模式切换联动清理")
    func sessionTextEditLifecycle() {
        let session = DrawingSession()
        session.activate(tool: .text)
        session.setMode(.select)
        session.setSelection(id: "existing", panel: .upper)
        #expect(session.selectedDrawingID == "existing")

        let a0 = DrawingAnchor(period: .m15, candleIndex: 10, price: 15)
        let tail = DrawingAnchor(period: .m15, candleIndex: 12, price: 14)
        session.setMode(.draw)
        session.beginTextCreation(
            panel: .upper,
            anchor: a0,
            tailAnchor: tail,
            style: DrawingTextDefaultStyle(fontSize: 16, textColorToken: .cyan, textForm: .borderFilled)
        )
        #expect(session.isTextEditingActive == true)
        #expect(session.selectedDrawingID == nil)
        #expect(session.activeTextEdit?.isKeyboardFocused == true)

        session.updateTextDraft("草稿内容")
        #expect(session.activeTextEdit?.draftText == "草稿内容")

        session.setTextKeyboardFocused(false)
        #expect(session.activeTextEdit?.isKeyboardFocused == false)

        session.discardPendingAnchors()
        #expect(session.isTextEditingActive == false)

        // locked == true 或非 .text 拒收 beginTextEditing
        let lockedText = makeTextObject(locked: true)
        session.beginTextEditing(drawing: lockedText, panel: .upper, keyboardFocused: false)
        #expect(session.isTextEditingActive == false)

        let hline = DrawingObject(
            id: "H1", toolType: .horizontal,
            anchors: [DrawingAnchor(period: .daily, candleIndex: 3, price: 10)],
            isExtended: false, panelPosition: 0, period: .daily
        )
        session.beginTextEditing(drawing: hline, panel: .upper, keyboardFocused: false)
        #expect(session.isTextEditingActive == false)

        let editable = makeTextObject(locked: false)
        session.beginTextEditing(drawing: editable, panel: .upper, keyboardFocused: false)
        #expect(session.isTextEditingActive == true)
        #expect(session.activeTextEdit?.isKeyboardFocused == false)

        session.deactivate()
        #expect(session.isTextEditingActive == false)
    }

    @Test("C1 回归防线：stageTextCreation + commitPending 即使 defaultStyle.colorToken == .black 也不覆盖字色")
    func commitPendingPreservesStagedTextColorTokenAndStyle() throws {
        let session = DrawingSession()
        session.activate(tool: .text)
        var lineDefault = DrawingDefaultStyle()
        lineDefault.colorToken = .black
        session.setDefaultStyle(lineDefault)
        #expect(session.pendingAnchors.isEmpty)

        let p = Period.m15
        let anchor = DrawingAnchor(period: p, candleIndex: 8, price: 20)
        let tail = DrawingAnchor(period: p, candleIndex: 10, price: 18)
        let staged = DrawingObject(
            toolType: .text,
            anchors: [anchor],
            isExtended: false,
            panelPosition: 0,
            period: p,
            colorToken: .orange,
            text: "实盘标注",
            fontSize: 16,
            textColorToken: .orange,
            textForm: .borderTransparent,
            tailAnchor: tail
        )
        session.stageTextCreation(staged)

        let committed = try #require(session.commitPending(panelPosition: 1))
        #expect(committed.toolType == .text)
        #expect(committed.panelPosition == 1)
        #expect(committed.text == "实盘标注")
        #expect(committed.fontSize == 16)
        #expect(committed.textColorToken == .orange)
        #expect(committed.colorToken == .orange)
        #expect(committed.textForm == .borderTransparent)
        #expect(committed.tailAnchor == tail)
    }

    @Test("3 个原子引擎写入 API 的 6 道门、D80 未变短路与条件 fontSize 值域闸")
    func atomicEngineWritersSixGatesAndNoop() throws {
        let obj = makeTextObject(id: "T1", period: .daily)

        // ⓪ review 模式全拒
        let eReview = TrainingEngine.preview(mode: .review)
        eReview.injectDrawingsForTesting([obj])
        #expect(eReview.updateDrawingText(id: "T1", text: "新字") == false)
        #expect(eReview.updateDrawingTextStyle(id: "T1", fontSize: 16, textColorToken: .blue, textForm: .plain, tailAnchor: obj.tailAnchor) == false)
        #expect(eReview.updateDrawingTextGeometry(id: "T1", anchor: obj.anchors[0], tailAnchor: nil) == false)

        // normal 模式测剩余门控
        let e = TrainingEngine.preview()
        e.injectDrawingsForTesting([obj])

        // ② locked 拒写
        #expect(e.setDrawingLocked(id: "T1", locked: true) == true)
        #expect(e.updateDrawingText(id: "T1", text: "新字") == false)
        #expect(e.updateDrawingTextStyle(id: "T1", fontSize: 18, textColorToken: .cyan, textForm: .borderFilled, tailAnchor: obj.tailAnchor) == false)
        #expect(e.updateDrawingTextGeometry(id: "T1", anchor: DrawingAnchor(period: .daily, candleIndex: 4, price: 11), tailAnchor: obj.tailAnchor) == false)
        #expect(e.setDrawingLocked(id: "T1", locked: false) == true)

        // 空文本拒写
        let rev0 = e.drawingsRevision
        #expect(e.updateDrawingText(id: "T1", text: "   \n ") == false)
        #expect(e.drawingsRevision == rev0)

        // 跨周期 / 非有限拒写
        #expect(e.updateDrawingTextStyle(id: "T1", fontSize: 16, textColorToken: .red, textForm: .borderFilled, tailAnchor: DrawingAnchor(period: .m60, candleIndex: 5, price: 10)) == false)
        #expect(e.updateDrawingTextStyle(id: "T1", fontSize: 16, textColorToken: .red, textForm: .borderFilled, tailAnchor: DrawingAnchor(period: .daily, candleIndex: 5, price: .nan)) == false)
        #expect(e.updateDrawingTextGeometry(id: "T1", anchor: DrawingAnchor(period: .m60, candleIndex: 3, price: 10), tailAnchor: nil) == false)
        #expect(e.updateDrawingTextGeometry(id: "T1", anchor: DrawingAnchor(period: .daily, candleIndex: 3, price: .infinity), tailAnchor: nil) == false)

        // 非法新字号拒写，但放行历史自带越界字号改颜色/形式
        #expect(e.updateDrawingTextStyle(id: "T1", fontSize: 99, textColorToken: .red, textForm: .borderFilled, tailAnchor: obj.tailAnchor) == false)
        let legacyCorruptFont = makeTextObject(id: "T_OLD", period: .daily, fontSize: 99)
        e.injectDrawingsForTesting([obj, legacyCorruptFont])
        #expect(e.updateDrawingTextStyle(id: "T_OLD", fontSize: 99, textColorToken: .cyan, textForm: .borderFilled, tailAnchor: legacyCorruptFont.tailAnchor) == true)
        #expect(e.drawings.first(where: { $0.id == "T_OLD" })?.fontSize == 99)
        #expect(e.drawings.first(where: { $0.id == "T_OLD" })?.textColorToken == .cyan)

        // ②b 非 .text 工具拒写
        let hline = DrawingObject(id: "H1", toolType: .horizontal, anchors: [DrawingAnchor(period: .daily, candleIndex: 1, price: 10)], isExtended: false, panelPosition: 0, period: .daily)
        e.injectDrawingsForTesting([obj, hline])
        #expect(e.updateDrawingText(id: "H1", text: "abc") == false)
        #expect(e.updateDrawingTextStyle(id: "H1", fontSize: 16, textColorToken: .blue, textForm: .plain, tailAnchor: nil) == false)
        #expect(e.updateDrawingTextGeometry(id: "H1", anchor: hline.anchors[0], tailAnchor: nil) == false)

        // ③ raw-aware lossy 门拒写
        let rawFuture = #"[{"id":"LF","toolType":"text","anchors":[{"period":"m3","candleIndex":3,"price":10}],"isExtended":false,"panelPosition":0,"revealTick":0,"period":"m3","text":"hi","fontSize":14,"textColorToken":"orange","textForm":"borderTransparent","futureKey":1}]"#
        let lossy = try LossyDrawingArray.decode(Data(rawFuture.utf8))
        let eLossy = makeEngineWithLossy(lossy)
        #expect(eLossy.updateDrawingText(id: "LF", text: "changed") == false)

        // D80 未变短路：返回 true，但不递增 revision，不挤掉已有撤销栈
        #expect(e.updateDrawingText(id: "T1", text: "第一次修改") == true)
        let revAfterEdit = e.drawingsRevision
        #expect(e.updateDrawingText(id: "T1", text: "第一次修改") == true)
        #expect(e.drawingsRevision == revAfterEdit)
        #expect(e.undoDrawing() == true)
        #expect(e.drawings.first(where: { $0.id == "T1" })?.text == "原始文字")
    }

    @Test("performDrawingAction 与 applyUndoEntry 对 textDefaultDelta 的成对撤销/重做及同工具失配清理")
    func textDefaultDeltaUndoRedoPairing() {
        let e = TrainingEngine.preview()
        e.toggleDrawingMode()
        e.drawingSession.activate(tool: .text)
        let p = e.upperPanel.period
        let tail = DrawingAnchor(period: p, candleIndex: 5, price: 9)
        let obj = makeTextObject(id: "T1", period: p, textColorToken: .orange, textForm: .borderTransparent, tailAnchor: tail)
        #expect(e.appendDrawing(obj) == true)

        e.performDrawingAction {
            var nextDefault = e.drawingSession.textDefaultStyle
            nextDefault.fontSize = 20
            nextDefault.textColorToken = .purple
            nextDefault.textForm = .borderFilled
            e.drawingSession.setTextDefaultStyle(nextDefault)
            let ok = e.updateDrawingTextStyle(
                id: "T1",
                fontSize: nextDefault.fontSize,
                textColorToken: nextDefault.textColorToken,
                textForm: nextDefault.textForm,
                tailAnchor: obj.tailAnchor
            )
            #expect(ok == true)
        }

        #expect(e.drawingSession.textDefaultStyle.fontSize == 20)
        #expect(e.drawings[0].textColorToken == .purple)
        #expect(e.undoDrawing() == true)
        #expect(e.drawingSession.textDefaultStyle.fontSize == 14)
        #expect(e.drawingSession.textDefaultStyle.textColorToken == .orange)
        #expect(e.drawings[0].textColorToken == .orange)
        #expect(e.redoDrawing() == true)
        #expect(e.drawingSession.textDefaultStyle.fontSize == 20)
        #expect(e.drawings[0].textForm == .borderFilled)

        // 仅改默认不改 drawings 时，让栈顶同工具 textDefaultDelta 失效
        e.performDrawingAction {
            var newer = e.drawingSession.textDefaultStyle
            newer.fontSize = 24
            e.drawingSession.setTextDefaultStyle(newer)
        }
        #expect(e.undoDrawing() == true)
        #expect(e.drawingSession.textDefaultStyle.fontSize == 24)
    }
}
