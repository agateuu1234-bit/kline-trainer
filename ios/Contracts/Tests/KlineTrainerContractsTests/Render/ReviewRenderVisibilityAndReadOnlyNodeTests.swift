import Testing
import CoreGraphics
@testable import KlineTrainerContracts

@MainActor
@Suite("P5 D212: 双层可见性与命中(D40)、虚影放大镜传播、原训练线只读节点状态")
struct ReviewRenderVisibilityAndReadOnlyNodeTests {

    private func mapper() -> CoordinateMapper {
        let viewport = ChartViewport(
            startIndex: 0,
            visibleCount: 80,
            pixelShift: 0,
            geometry: ChartGeometry(candleStep: 10, candleWidth: 7, gap: 3),
            priceRange: PriceRange(min: 9, max: 12),
            mainChartFrame: CGRect(x: 0, y: 0, width: 800, height: 240)
        )
        return CoordinateMapper(viewport: viewport, displayScale: 2)
    }

    private func upperHLine(_ id: DrawingID, price: Double = 10.3, revealTick: Int = 0) -> DrawingObject {
        DrawingObject(
            id: id,
            toolType: .horizontal,
            anchors: [DrawingAnchor(period: .m60, candleIndex: 0, price: price)],
            isExtended: false,
            panelPosition: 0,
            revealTick: revealTick,
            period: .m60
        )
    }

    @Test("D40 & D212: 隐藏原线默认不渲染且不可命中；全部显示时呈虚影可命中为 .original")
    func hiddenOriginalExclusionAndRevealGhostHitTesting() {
        let e = TrainingEngine.preview(mode: .review) // upper=.m60, lower=.daily
        let o1 = upperHLine("O1", price: 10.3)
        let o2 = upperHLine("O2", price: 10.7)
        e.injectDrawingsForTesting([o1, o2])
        #expect(e.setReviewOriginalHidden("O1", hidden: true) == true)

        let m = CoordinateMapper(
            viewport: ChartViewport(
                startIndex: 0,
                visibleCount: 80,
                pixelShift: 0,
                geometry: ChartGeometry(candleStep: 10, candleWidth: 7, gap: 3),
                priceRange: PriceRange(min: 9.5, max: 11.5),
                mainChartFrame: CGRect(x: 0, y: 0, width: 800, height: 240)
            ),
            displayScale: 2
        )
        let tapOnO1 = CGPoint(x: 400, y: m.priceToY(10.3))
        let tools: [DrawingToolType: any DrawingTool] = [.horizontal: HorizontalLineTool()]

        // 默认态（revealingHiddenOriginals = false）：O1 不进 entries、不进 ghostDrawingIDs、不可命中
        let normalRes = RenderStateBuilder.visibleDrawingsWithLayers(
            engine: e, panel: .upper, tick: 7, revealingHiddenOriginals: false
        )
        #expect(normalRes.entries.map(\.drawing.id) == ["O2"])
        #expect(normalRes.entries.map(\.layer) == [.original])
        #expect(normalRes.ghostDrawingIDs.isEmpty)
        #expect(DrawingHitTester.firstHitLayered(in: normalRes.entries, point: tapOnO1, mapper: m, tools: tools) == nil)

        // 全部显示态（revealingHiddenOriginals = true）：O1 进 entries 且标识为虚影，并可命中为 .original
        let revealRes = RenderStateBuilder.visibleDrawingsWithLayers(
            engine: e, panel: .upper, tick: 7, revealingHiddenOriginals: true
        )
        #expect(revealRes.entries.map(\.drawing.id) == ["O1", "O2"])
        #expect(revealRes.entries.map(\.layer) == [.original, .original])
        #expect(revealRes.ghostDrawingIDs == ["O1"])
        let hit = DrawingHitTester.firstHitLayered(in: revealRes.entries, point: tapOnO1, mapper: m, tools: tools)
        #expect(hit?.drawing.id == "O1")
        #expect(hit?.layer == .original)
    }

    @Test("D33 & D212: 同坐标重合时 .review 优先于 .original（z-order 最上层优先）")
    func overlappingOriginalAndReviewHitsReviewFirst() {
        let e = TrainingEngine.preview(mode: .review)
        e.injectDrawingsForTesting([upperHLine("ORIG", price: 10.3)])
        #expect(e.appendReviewDrawing(upperHLine("REV", price: 10.3)) == true)

        let res = RenderStateBuilder.visibleDrawingsWithLayers(engine: e, panel: .upper, tick: 7)
        #expect(res.entries.map(\.drawing.id) == ["ORIG", "REV"])
        #expect(res.entries.map(\.layer) == [.original, .review])

        let m = CoordinateMapper(
            viewport: ChartViewport(
                startIndex: 0,
                visibleCount: 80,
                pixelShift: 0,
                geometry: ChartGeometry(candleStep: 10, candleWidth: 7, gap: 3),
                priceRange: PriceRange(min: 9.5, max: 11.5),
                mainChartFrame: CGRect(x: 0, y: 0, width: 800, height: 240)
            ),
            displayScale: 2
        )
        let tap = CGPoint(x: 400, y: m.priceToY(10.3))
        let hit = DrawingHitTester.firstHitLayered(
            in: res.entries,
            point: tap,
            mapper: m,
            tools: [.horizontal: HorizontalLineTool()]
        )
        #expect(hit?.drawing.id == "REV")
        #expect(hit?.layer == .review)
    }

    @Test("visibleDrawingsWithLayers 保留面板/渐显/注册表门与拖动/文字实时投影（且不误改 original）")
    func visibleDrawingsWithLayers_preservesGatesAndProjections() {
        let e = TrainingEngine.preview(mode: .review)
        let origText = DrawingObject(
            id: "OT1",
            toolType: .text,
            anchors: [DrawingAnchor(period: .m60, candleIndex: 0, price: 10.3)],
            isExtended: false,
            panelPosition: 0,
            revealTick: 0,
            period: .m60,
            text: "original text",
            fontSize: 14,
            textColorToken: .orange,
            textForm: .plain,
            tailAnchor: nil
        )
        let lateRev = upperHLine("LATE_REV", price: 10.5, revealTick: 7)
        let lowerRev = DrawingObject(
            id: "LOW_REV",
            toolType: .horizontal,
            anchors: [DrawingAnchor(period: .daily, candleIndex: 0, price: 10.7)],
            isExtended: false,
            panelPosition: 1,
            revealTick: 0,
            period: .daily
        )
        let activeRev = upperHLine("ACT_REV", price: 10.4, revealTick: 0)
        e.injectDrawingsForTesting([origText])
        #expect(e.appendReviewDrawing(lateRev) == true)
        #expect(e.appendReviewDrawing(lowerRev) == true)
        #expect(e.appendReviewDrawing(activeRev) == true)

        e.drawingSession.activate(tool: .horizontal)
        e.drawingSession.setMode(.select)
        e.drawingSession.setSelection(id: "ACT_REV", panel: .upper, layer: .review)
        let draggedAnchor = DrawingAnchor(period: .m60, candleIndex: 1, price: 11.1)
        e.drawingSession.beginNodeDrag(
            DrawingSession.NodeDragOwner(
                panel: .upper,
                drawingID: "ACT_REV",
                anchorIndex: 0,
                grabPoint: .zero,
                mode: .singleAnchor
            ),
            payload: .single(draggedAnchor)
        )

        let tick3 = RenderStateBuilder.visibleDrawingsWithLayers(engine: e, panel: .upper, tick: 3)
        #expect(tick3.entries.map(\.drawing.id) == ["OT1", "ACT_REV"])
        #expect(tick3.entries.map(\.layer) == [.original, .review])
        #expect(tick3.entries[1].drawing.anchors.first == draggedAnchor)

        e.drawingSession.setMode(.draw)
        e.drawingSession.beginTextCreation(
            panel: .upper,
            anchor: DrawingAnchor(period: .m60, candleIndex: 0, price: 10.2),
            tailAnchor: nil,
            style: DrawingTextDefaultStyle()
        )
        e.drawingSession.updateTextDraft("draft")
        let tick3WithText = RenderStateBuilder.visibleDrawingsWithLayers(engine: e, panel: .upper, tick: 3)
        #expect(tick3WithText.entries.map(\.drawing.id) == ["OT1", "ACT_REV", DrawingSession.textDraftPreviewID])
        #expect(tick3WithText.entries.map(\.layer) == [.original, .review, .review])
        #expect(tick3WithText.entries.last?.drawing.text == "draft")
    }

    @Test("RenderStateBuilder.make 注入 ghostDrawingIDs、selectedDrawingIsReadOnly、并支持复盘周期线无节点拖动预览")
    func renderStateMake_setsReadOnlyAndNodelessReviewPreview() {
        let e = TrainingEngine.preview(mode: .review)
        let orig = upperHLine("O1", price: 10.3)
        let revCycle = DrawingObject(
            id: "RC1",
            toolType: .cycle,
            anchors: [
                DrawingAnchor(period: .m60, candleIndex: 0, price: 10.3),
                DrawingAnchor(period: .m60, candleIndex: 1, price: 10.4),
            ],
            isExtended: false,
            panelPosition: 0,
            revealTick: 0,
            period: .m60
        )
        e.injectDrawingsForTesting([orig])
        #expect(e.appendReviewDrawing(revCycle) == true)
        #expect(e.setReviewOriginalHidden("O1", hidden: true) == true)
        e.drawingSession.setRevealingHiddenOriginals(true)

        e.drawingSession.activate(tool: .horizontal)
        e.drawingSession.setMode(.select)
        e.drawingSession.setSelection(id: "O1", panel: .upper, layer: .original)

        let bounds = CGRect(x: 0, y: 0, width: 800, height: 600)
        let upperOriginalSelected = RenderStateBuilder.make(engine: e, panel: .upper, bounds: bounds)
        #expect(upperOriginalSelected.ghostDrawingIDs == ["O1"])
        #expect(upperOriginalSelected.selectedDrawingID == "O1")
        #expect(upperOriginalSelected.selectedDrawingIsReadOnly == true)
        #expect(upperOriginalSelected.selectedNodeIndex == nil)

        let lowerUnselected = RenderStateBuilder.make(engine: e, panel: .lower, bounds: bounds)
        #expect(lowerUnselected.selectedDrawingIsReadOnly == false)

        // 选中 .review 层周期线并拖移 -> selectedDrawingIsReadOnly == false 且生成 nodelessDragPreview
        e.drawingSession.setSelection(id: "RC1", panel: .upper, layer: .review)
        e.drawingSession.beginNodeDrag(
            DrawingSession.NodeDragOwner(
                panel: .upper,
                drawingID: "RC1",
                anchorIndex: 0,
                grabPoint: .zero,
                mode: .cycleSpacing
            ),
            payload: .all(revCycle.anchors)
        )
        e.drawingSession.setNodeDragTranslationX(20)
        let upperReviewDragging = RenderStateBuilder.make(engine: e, panel: .upper, bounds: bounds)
        #expect(upperReviewDragging.selectedDrawingIsReadOnly == false)
        #expect(upperReviewDragging.nodelessDragPreview?.drawingID == "RC1")
        #expect(upperReviewDragging.nodelessDragPreview?.mode == .cycleSpacing)
    }

    @Test("DrawingNodeGeometry.readOnlyAnchorMarks 覆盖无节点工具(.cycle/.fib)与文本工具(含/不含 tail)")
    func readOnlyAnchorMarks_coversAllToolTypesIncludingCycleFibAndText() {
        let m = mapper()

        let cycle = DrawingObject(
            id: "C1",
            toolType: .cycle,
            anchors: [
                DrawingAnchor(period: .m60, candleIndex: 5, price: 10),
                DrawingAnchor(period: .m60, candleIndex: 15, price: 11),
            ],
            isExtended: false,
            panelPosition: 0
        )
        let cycleMarks = DrawingNodeGeometry.readOnlyAnchorMarks(for: cycle, mapper: m, isVisible: true, maxAnchors: 2)
        #expect(cycleMarks.count == 2)

        let plainText = DrawingObject(
            id: "T1",
            toolType: .text,
            anchors: [DrawingAnchor(period: .m60, candleIndex: 10, price: 10.5)],
            isExtended: false,
            panelPosition: 0,
            text: "plain",
            textForm: .plain,
            tailAnchor: nil
        )
        let plainMarks = DrawingNodeGeometry.readOnlyAnchorMarks(for: plainText, mapper: m, isVisible: true, maxAnchors: 1)
        #expect(plainMarks.count == 1)

        let boxedText = DrawingObject(
            id: "T2",
            toolType: .text,
            anchors: [DrawingAnchor(period: .m60, candleIndex: 10, price: 10.5)],
            isExtended: false,
            panelPosition: 0,
            text: "boxed",
            textForm: .borderFilled,
            tailAnchor: DrawingAnchor(period: .m60, candleIndex: 18, price: 11.0)
        )
        let boxedMarks = DrawingNodeGeometry.readOnlyAnchorMarks(for: boxedText, mapper: m, isVisible: true, maxAnchors: 1)
        #expect(boxedMarks.count == 2)

        #expect(DrawingNodeGeometry.readOnlyAnchorMarks(for: cycle, mapper: m, isVisible: false, maxAnchors: 2).isEmpty)
    }

    @Test("DrawingLoupeLayout.buildState 与 buildPendingPolylineState 透传 ghostDrawingIDs")
    func loupeLayoutPropagatesGhostDrawingIDs() {
        let vp = ChartViewport(
            startIndex: 0,
            visibleCount: 40,
            pixelShift: 0,
            geometry: ChartGeometry(candleStep: 10, candleWidth: 7, gap: 3),
            priceRange: PriceRange(min: 9, max: 12),
            mainChartFrame: CGRect(x: 0, y: 0, width: 400, height: 240)
        )
        let dragging = DrawingObject(
            id: "REV1",
            toolType: .trend,
            anchors: [
                DrawingAnchor(period: .m3, candleIndex: 2, price: 10),
                DrawingAnchor(period: .m3, candleIndex: 8, price: 11),
            ],
            isExtended: false,
            panelPosition: 0,
            period: .m3
        )
        let resolved = ResolvedNodeDrag(
            payload: .single(DrawingAnchor(period: .m3, candleIndex: 2, price: 10.2)),
            snapMatch: nil,
            loupeFocus: DrawingLoupeFocus(focalCandleIndex: 2, focalPrice: 10.2, draggingNodeIndex: 0)
        )
        let state = DrawingLoupeLayout.buildState(
            sourcePanel: .upper,
            scheme: .light,
            sourceViewport: vp,
            visibleCandles: [],
            baseDrawings: [dragging],
            draggingDrawing: dragging,
            anchorIndex: 0,
            resolved: resolved,
            displayScale: 2,
            ghostDrawingIDs: ["O1"]
        )
        #expect(state?.ghostDrawingIDs == ["O1"])

        let polyAnchor = DrawingAnchor(period: .m3, candleIndex: 4, price: 10.4)
        let polyResolved = ResolvedNodeDrag(
            payload: .polylineDraft(original: polyAnchor, current: polyAnchor),
            snapMatch: nil,
            loupeFocus: DrawingLoupeFocus(focalCandleIndex: 4, focalPrice: 10.4, draggingNodeIndex: 0)
        )
        let pendingState = DrawingLoupeLayout.buildPendingPolylineState(
            sourcePanel: .upper,
            scheme: .dark,
            sourceViewport: vp,
            visibleCandles: [],
            baseDrawings: [upperHLine("O1")],
            basePendingAnchors: [DrawingAnchor(period: .m3, candleIndex: 4, price: 10.4)],
            pendingStyle: DrawingDefaultStyle(),
            anchorIndex: 0,
            resolved: polyResolved,
            displayScale: 2,
            ghostDrawingIDs: ["O1"]
        )
        #expect(pendingState?.ghostDrawingIDs == ["O1"])
    }
}
