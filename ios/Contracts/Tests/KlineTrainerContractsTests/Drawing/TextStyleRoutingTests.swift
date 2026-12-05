// ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/TextStyleRoutingTests.swift
import CoreGraphics
import Testing
@testable import KlineTrainerContracts

@MainActor
@Suite("P3：文字专属样式面板路由、形式切换保留尾巴与撤销成对回滚")
struct TextStyleRoutingTests {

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

    private func makeText(
        id: DrawingID = "T1",
        period: Period,
        candleIndex: Int = 5,
        price: Double = 60,
        fontSize: Int = 14,
        color: DrawingColorToken = .orange,
        form: TextForm = .borderTransparent,
        tail: DrawingAnchor? = nil
    ) -> DrawingObject {
        DrawingObject(
            id: id, toolType: .text,
            anchors: [DrawingAnchor(period: period, candleIndex: candleIndex, price: price)],
            isExtended: false, panelPosition: 0, revealTick: 0, period: period,
            colorToken: color, text: "信号", fontSize: fontSize,
            textColorToken: color, textForm: form, tailAnchor: tail
        )
    }

    @Test("D11 形式切换：有尾 -> .plain 保留既有 tailAnchor 数据 -> 切回有框复用原尾巴；nil 切有框补确定性默认尾巴")
    func formSwitchPreservesOrSynthesizesTailAnchor() throws {
        let e = TrainingEngine.preview()
        let p = e.upperPanel.period
        let customTail = DrawingAnchor(period: p, candleIndex: 12, price: 35)
        let t1 = makeText(id: "T1", period: p, form: .borderTransparent, tail: customTail)
        let t2 = makeText(id: "T2", period: p, form: .plain, tail: nil)
        e.injectDrawingsForTesting([t1, t2])
        e.toggleDrawingMode()
        e.drawingSession.setMode(.select)
        e.drawingSession.setViewportMapper(mapper(), panel: .upper)

        // ① T1: .borderTransparent -> .plain -> .borderFilled 复用 customTail
        e.drawingSession.setSelection(id: "T1", panel: .upper)
        DrawingEditRouter.applyPanelTextStyleMutation({ $0.textForm = .plain }, engine: e)
        let afterPlain = try #require(e.drawings.first(where: { $0.id == "T1" }))
        #expect(afterPlain.textForm == .plain)
        #expect(afterPlain.tailAnchor == customTail)

        DrawingEditRouter.applyPanelTextStyleMutation({ $0.textForm = .borderFilled }, engine: e)
        let afterFilled = try #require(e.drawings.first(where: { $0.id == "T1" }))
        #expect(afterFilled.textForm == .borderFilled)
        #expect(afterFilled.tailAnchor == customTail)

        // ② T2: .plain (tail == nil) -> .borderTransparent 补确定性默认尾巴
        e.drawingSession.setSelection(id: "T2", panel: .upper)
        DrawingEditRouter.applyPanelTextStyleMutation({ $0.textForm = .borderTransparent }, engine: e)
        let afterSynthesized = try #require(e.drawings.first(where: { $0.id == "T2" }))
        #expect(afterSynthesized.tailAnchor == TextTool.defaultTailAnchor(from: t2.anchors[0], mapper: mapper()))
    }

    @Test("画线态改文字样式联动更新 textDefaultStyle 与自动选中气泡并单步成对撤销/重做；选择态不回写默认")
    func drawModePairsDefaultWithBubbleUndoWhileSelectModeDoesNotWriteDefault() {
        let e = TrainingEngine.preview()
        let p = e.upperPanel.period
        let obj = makeText(id: "T1", period: p, tail: DrawingAnchor(period: p, candleIndex: 7, price: 50))
        #expect(e.appendDrawing(obj) == true)
        e.toggleDrawingMode()
        e.drawingSession.activate(tool: .text)
        e.drawingSession.setViewportMapper(mapper(), panel: .upper)
        e.drawingSession.setCommittedSelection(id: "T1", panel: .upper)

        // .draw 模式修改字体与颜色：同步更新默认 + 气泡，且撤销一次全还原
        DrawingEditRouter.applyPanelTextStyleMutation({
            $0.fontSize = 20
            $0.textColorToken = .purple
        }, engine: e)
        #expect(e.drawingSession.textDefaultStyle.fontSize == 20)
        #expect(e.drawingSession.textDefaultStyle.textColorToken == .purple)
        #expect(e.drawings[0].fontSize == 20)
        #expect(e.drawings[0].textColorToken == .purple)

        #expect(DrawingEditRouter.undo(engine: e) == true)
        #expect(e.drawingSession.textDefaultStyle.fontSize == 14)
        #expect(e.drawingSession.textDefaultStyle.textColorToken == .orange)
        #expect(e.drawings[0].fontSize == 14)
        #expect(e.drawings[0].textColorToken == .orange)

        #expect(DrawingEditRouter.redo(engine: e) == true)
        #expect(e.drawingSession.textDefaultStyle.fontSize == 20)
        #expect(e.drawings[0].textColorToken == .purple)

        // .select 模式选中气泡修改样式：只改气泡，绝不回写 textDefaultStyle
        e.drawingSession.setMode(.select)
        e.drawingSession.setSelection(id: "T1", panel: .upper)
        DrawingEditRouter.applyPanelTextStyleMutation({
            $0.fontSize = 12
            $0.textColorToken = .blue
        }, engine: e)
        #expect(e.drawings[0].fontSize == 12)
        #expect(e.drawings[0].textColorToken == .blue)
        #expect(e.drawingSession.textDefaultStyle.fontSize == 20)
        #expect(e.drawingSession.textDefaultStyle.textColorToken == .purple)

        // .select 模式无选中：只改会话默认，不改既有画线
        e.drawingSession.clearSelection()
        DrawingEditRouter.applyPanelTextStyleMutation({ $0.textForm = .borderFilled }, engine: e)
        #expect(e.drawingSession.textDefaultStyle.textForm == .borderFilled)
        #expect(e.drawings[0].textForm == .borderTransparent)
    }
}
