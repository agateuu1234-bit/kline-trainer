// ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/TextNodeAndDragTests.swift
import CoreGraphics
import Testing
@testable import KlineTrainerContracts

@MainActor
@Suite("P3：TextTool 尾巴/本体拖动、边界夹取、溢出防护与编辑期拖动门")
struct TextNodeAndDragTests {

    private func mapper(candleStep: CGFloat = 10, startIndex: Int = 0, visibleCount: Int = 20,
                        frame: CGRect = CGRect(x: 0, y: 0, width: 200, height: 100),
                        priceMin: Double = 0, priceMax: Double = 100) -> CoordinateMapper {
        let geo = ChartGeometry(candleStep: candleStep, candleWidth: candleStep * 0.7, gap: candleStep * 0.3)
        let vp = ChartViewport(startIndex: startIndex, visibleCount: visibleCount, pixelShift: 0,
                               geometry: geo, priceRange: PriceRange(min: priceMin, max: priceMax),
                               mainChartFrame: frame)
        return CoordinateMapper(viewport: vp, displayScale: 2)
    }

    private func makeTextObject(
        id: DrawingID = "TXT-1",
        period: Period = .m60,
        anchor: DrawingAnchor? = nil,
        tailAnchor: DrawingAnchor? = nil,
        text: String = "关键支撑位",
        textForm: TextForm = .borderTransparent,
        locked: Bool = false
    ) -> DrawingObject {
        DrawingObject(
            id: id,
            toolType: .text,
            anchors: [anchor ?? DrawingAnchor(period: period, candleIndex: 8, price: 60)],
            isExtended: false,
            panelPosition: 0,
            revealTick: 0,
            period: period,
            colorToken: .orange,
            locked: locked,
            text: text,
            fontSize: 14,
            textColorToken: .orange,
            textForm: textForm,
            tailAnchor: tailAnchor
        )
    }

    @Test("尾巴 360° 拖动可移至四象限及气泡内部，且越界夹取后仍保持 .real 尾巴节点")
    func tailDrag360AndInsideBubbleAndEdgeClamp() throws {
        let m = mapper()
        let tool = TextTool()
        let anchor = DrawingAnchor(period: .m60, candleIndex: 8, price: 60)
        let tail = DrawingAnchor(period: .m60, candleIndex: 10, price: 45)
        let obj = makeTextObject(anchor: anchor, tailAnchor: tail)
        let owner = DrawingSession.NodeDragOwner(
            panel: .upper, drawingID: "TXT-1", anchorIndex: DrawingNodeGeometry.textTailNodeIndex,
            grabPoint: .zero, mode: .textTail
        )

        // 四方向偏移（右上、左上、左下、右下）均可生成有效 .textGeometry，主锚不变
        for delta in [CGPoint(x: 30, y: -20), CGPoint(x: -30, y: -20),
                      CGPoint(x: -30, y: 20), CGPoint(x: 30, y: 20)] {
            let p = DrawingNodeDrag.computePayload(drawing: obj, owner: owner, translation: delta, mapper: m, tool: tool)
            guard case let .textGeometry(a, t)? = p, let t else {
                Issue.record("方向 \(delta) 未返回 .textGeometry"); continue
            }
            #expect(a == anchor)
            #expect(t != tail)
        }

        // 将尾巴正好拖到气泡中心内部仍合法（退化为无尖刺框，但保留 .real 节点）
        let bubbleCenterDelta = CGPoint(
            x: (m.indexToX(anchor.candleIndex) - m.indexToX(tail.candleIndex)),
            y: (m.priceToY(anchor.price) - m.priceToY(tail.price))
        )
        let insidePayload = DrawingNodeDrag.computePayload(
            drawing: obj, owner: owner, translation: bubbleCenterDelta, mapper: m, tool: tool
        )
        guard case let .textGeometry(_, insideTail)? = insidePayload, let insideTail else {
            Issue.record("拖入气泡内部不应 nil"); return
        }
        #expect(insideTail.candleIndex == anchor.candleIndex)

        // 大幅拖出右边界后仍能产出一个 .real 节点
        let clamped = DrawingNodeDrag.computePayload(
            drawing: obj, owner: owner, translation: CGPoint(x: 5000, y: -5000), mapper: m, tool: tool
        )
        guard case let .textGeometry(ca, ct)? = clamped, let ct else {
            Issue.record("越界夹取不应 nil"); return
        }
        let cand = makeTextObject(anchor: ca, tailAnchor: ct)
        let marks = DrawingNodeGeometry.marks(
            for: cand, mapper: m, isVisible: tool.isVisible(drawing: cand, mapper: m),
            maxAnchors: tool.requiredAnchors.upperBound
        )
        #expect(marks.contains { if case .real(DrawingNodeGeometry.textTailNodeIndex, _) = $0 { return true }; return false })
    }

    @Test("气泡刚体平移 .textTranslate：边界夹取后按 netIdx/netPrice 同步移尾巴；.plain 无尾巴也安全平移")
    func translateBubbleClampsAndMovesTailRigidly() throws {
        let m = mapper()
        let tool = TextTool()
        let anchor = DrawingAnchor(period: .m60, candleIndex: 8, price: 60)
        let tail = DrawingAnchor(period: .m60, candleIndex: 11, price: 42)
        let obj = makeTextObject(anchor: anchor, tailAnchor: tail, textForm: .borderFilled)
        let owner = DrawingSession.NodeDragOwner(
            panel: .upper, drawingID: "TXT-1", anchorIndex: 0, grabPoint: .zero, mode: .textTranslate
        )

        let payload = DrawingNodeDrag.computePayload(
            drawing: obj, owner: owner, translation: CGPoint(x: -5000, y: -5000), mapper: m, tool: tool
        )
        guard case let .textGeometry(newAnchor, newTail)? = payload, let newTail else {
            Issue.record("期望 .textGeometry 含刚体平移尾巴"); return
        }
        let netIdx = newAnchor.candleIndex - anchor.candleIndex
        let netPrice = newAnchor.price - anchor.price
        #expect(newAnchor.candleIndex >= 0 && newAnchor.candleIndex < 20)
        #expect(newTail.candleIndex == tail.candleIndex + netIdx)
        #expect(abs((newTail.price - tail.price) - netPrice) < 1e-12)
        #expect(tool.isVisible(drawing: makeTextObject(anchor: newAnchor, tailAnchor: newTail), mapper: m) == true)

        // .plain（tailAnchor == nil）同样支持平移且 tailAnchor 保持 nil
        let plain = makeTextObject(anchor: anchor, tailAnchor: nil, textForm: .plain)
        let plainPayload = DrawingNodeDrag.computePayload(
            drawing: plain, owner: owner, translation: CGPoint(x: 20, y: 10), mapper: m, tool: tool
        )
        guard case let .textGeometry(pa, pt)? = plainPayload else {
            Issue.record(".plain 平移应成功"); return
        }
        #expect(pt == nil)
        #expect(pa.candleIndex == anchor.candleIndex + 2)
    }

    @Test("极限 Int.min / Int.max candleIndex 拖动与夹取绝不溢出崩溃")
    func extremeCandleIndexDoesNotOverflowTrap() {
        let m = mapper(startIndex: 10, visibleCount: 20)
        let tool = TextTool()
        let anchor = DrawingAnchor(period: .m60, candleIndex: 15, price: 50)
        let extremeTail = DrawingAnchor(period: .m60, candleIndex: Int.min, price: 50)
        let obj = makeTextObject(anchor: anchor, tailAnchor: extremeTail)
        let tailOwner = DrawingSession.NodeDragOwner(
            panel: .upper, drawingID: "TXT-1", anchorIndex: DrawingNodeGeometry.textTailNodeIndex,
            grabPoint: .zero, mode: .textTail
        )
        _ = DrawingNodeDrag.computePayload(
            drawing: obj, owner: tailOwner, translation: CGPoint(x: -500, y: 0), mapper: m, tool: tool
        )

        let transOwner = DrawingSession.NodeDragOwner(
            panel: .upper, drawingID: "TXT-1", anchorIndex: 0, grabPoint: .zero, mode: .textTranslate
        )
        let moved = DrawingNodeDrag.computePayload(
            drawing: obj, owner: transOwner, translation: CGPoint(x: 20, y: 0), mapper: m, tool: tool
        )
        #expect(moved != nil)
    }

    @Test("nodeDragPreconditions：locked/键盘弹出/.creating/输入条盾区拒收，底栏安静编辑态放行直拖")
    func nodeDragPreconditionsBlockedWhenLockedOrEditingText() {
        let e = TrainingEngine.preview()
        let p = e.upperPanel.period
        let obj = makeTextObject(id: "T1", period: p, tailAnchor: DrawingAnchor(period: p, candleIndex: 0, price: 9))
        e.injectDrawingsForTesting([obj])
        e.recordRenderBounds(CGRect(x: 0, y: 0, width: 320, height: 480), panel: .upper)
        e.recordRenderBounds(CGRect(x: 0, y: 0, width: 320, height: 480), panel: .lower)
        e.beginDrawingSession(tool: .text)
        e.drawingSession.setMode(.select)
        e.drawingSession.setSelection(id: "T1", panel: .upper)
        #expect(DrawingEditRouter.nodeDragPreconditions(engine: e, panel: .upper, point: .zero) == true)

        // D191：选中气泡后底栏安静输入条（!isKeyboardFocused）允许直接拖气泡/尾巴
        e.drawingSession.beginTextEditing(drawing: obj, panel: .upper, keyboardFocused: false)
        #expect(DrawingEditRouter.nodeDragPreconditions(engine: e, panel: .upper, point: .zero) == true)

        // 若触点落在输入条盾区内，仍必须拒收
        e.drawingSession.setTextInputShield(CGRect(x: 0, y: 0, width: 100, height: 50), panel: .upper)
        #expect(DrawingEditRouter.nodeDragPreconditions(engine: e, panel: .upper, point: CGPoint(x: 10, y: 10)) == false)
        e.drawingSession.clearTextInputShields()

        // 系统键盘聚焦弹出时拒收拖动
        e.drawingSession.setTextKeyboardFocused(true)
        #expect(DrawingEditRouter.nodeDragPreconditions(engine: e, panel: .upper, point: .zero) == false)

        // 新建草稿未定稿前（即使键盘收起）拒收拖动
        e.drawingSession.setMode(.draw)
        e.drawingSession.beginTextCreation(
            panel: .upper,
            anchor: DrawingAnchor(period: p, candleIndex: 0, price: 10),
            tailAnchor: nil,
            style: e.drawingSession.textDefaultStyle
        )
        #expect(e.drawingSession.isTextEditingActive == true)
        e.drawingSession.setTextKeyboardFocused(false)
        #expect(DrawingEditRouter.nodeDragPreconditions(engine: e, panel: .upper, point: .zero) == false)

        // 重新选中后恢复放行，锁定时拒收
        e.drawingSession.clearTextEdit()
        e.drawingSession.setMode(.select)
        e.drawingSession.setSelection(id: "T1", panel: .upper)
        #expect(DrawingEditRouter.nodeDragPreconditions(engine: e, panel: .upper, point: .zero) == true)

        #expect(e.setDrawingLocked(id: "T1", locked: true) == true)
        #expect(DrawingEditRouter.nodeDragPreconditions(engine: e, panel: .upper, point: .zero) == false)
    }
}
