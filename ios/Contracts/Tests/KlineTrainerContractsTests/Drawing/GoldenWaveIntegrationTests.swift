import CoreGraphics
import Testing
@testable import KlineTrainerContracts

@MainActor
@Suite("P2a 集成：黄金率与波浪尺节点拖动、同周期不变量与样式生命周期")
struct GoldenWaveIntegrationTests {

    private static let frame = CGRect(x: 0, y: 0, width: 400, height: 300)

    private static func makeMapper(
        startIndex: Int = 0,
        visibleCount: Int = 40,
        minPrice: Double = 0,
        maxPrice: Double = 100
    ) -> CoordinateMapper {
        CoordinateMapper(
            viewport: ChartViewport(
                startIndex: startIndex,
                visibleCount: visibleCount,
                pixelShift: 0,
                geometry: ChartGeometry(candleStep: 10, candleWidth: 8, gap: 2),
                priceRange: PriceRange(min: minPrice, max: maxPrice),
                mainChartFrame: frame
            ),
            displayScale: 2
        )
    }

    private static func point(for anchor: DrawingAnchor, mapper: CoordinateMapper) -> CGPoint {
        CGPoint(x: mapper.indexToX(anchor.candleIndex), y: mapper.priceToY(anchor.price))
    }

    private static func makeEngineWithBounds() -> TrainingEngine {
        let e = TrainingEngine.preview()
        e.recordRenderBounds(frame, panel: .upper)
        e.recordRenderBounds(frame, panel: .lower)
        return e
    }

    @Test("节点投影与近邻命中：golden 2 锚 / wave 3 锚（.segment/.ray）、出屏 .proxy 与近邻歧义")
    func nodeProjectionProxyAndNearestHitTest() {
        let m = Self.makeMapper(startIndex: 10, visibleCount: 40)
        // Golden: anchor 0 在屏 (20, 30), anchor 1 在屏 (35, 70)
        let g = DrawingObject(
            id: "G-NODE",
            toolType: .golden,
            anchors: [
                DrawingAnchor(period: .m3, candleIndex: 20, price: 30),
                DrawingAnchor(period: .m3, candleIndex: 35, price: 70),
            ],
            isExtended: false, panelPosition: 0, revealTick: 0, period: .m3,
            lineSubType: .segment, lineStyle: .solid, thickness: 1, colorToken: .orange, labelMode: .right
        )
        let gTool = GoldenRatioTool()
        let gMarks = DrawingNodeGeometry.marks(
            for: g, mapper: m, isVisible: gTool.isVisible(drawing: g, mapper: m), maxAnchors: 2
        )
        #expect(gMarks.count == 2)
        if case .real(0, let p0) = gMarks[0], case .real(1, let p1) = gMarks[1] {
            #expect(p0 == Self.point(for: g.anchors[0], mapper: m))
            #expect(p1 == Self.point(for: g.anchors[1], mapper: m))
        } else {
            Issue.record("golden 应产出 2 个 .real 节点")
        }

        // Wave .ray: anchor 0 出屏 (candleIndex=2 < startIndex=10 → .proxy), anchor 1/2 在屏 (.real)
        let w = DrawingObject(
            id: "W-NODE",
            toolType: .wave,
            anchors: [
                DrawingAnchor(period: .m3, candleIndex: 2, price: 20),
                DrawingAnchor(period: .m3, candleIndex: 22, price: 50),
                DrawingAnchor(period: .m3, candleIndex: 24, price: 25),
            ],
            isExtended: true, panelPosition: 0, revealTick: 0, period: .m3,
            lineSubType: .ray, lineStyle: .solid, thickness: 1, colorToken: .blue, labelMode: .left
        )
        let wTool = WaveRulerTool()
        let wVisible = wTool.isVisible(drawing: w, mapper: m)
        let wMarks = DrawingNodeGeometry.marks(for: w, mapper: m, isVisible: wVisible, maxAnchors: 3)
        #expect(wMarks.count == 3)
        if case .proxy = wMarks[0] {} else { Issue.record("w.anchors[0] 应在屏外产出 .proxy") }
        #expect(DrawingNodeGeometry.hitTestNode(
            point: CGPoint(x: 0, y: m.priceToY(20)),
            drawing: w, mapper: m, isVisible: wVisible, maxAnchors: 3
        ) == nil)
        #expect(DrawingNodeGeometry.hitTestNode(
            point: Self.point(for: w.anchors[2], mapper: m),
            drawing: w, mapper: m, isVisible: wVisible, maxAnchors: 3
        ) == 2)

        // 近邻歧义：a1(22, 50) 与 a2(23, 50) 仅隔 10pt，点击更靠近 a2 时返 2，更靠近 a1 时返 1
        let wClose = DrawingObject(
            id: "W-CLOSE",
            toolType: .wave,
            anchors: [
                DrawingAnchor(period: .m3, candleIndex: 15, price: 20),
                DrawingAnchor(period: .m3, candleIndex: 22, price: 50),
                DrawingAnchor(period: .m3, candleIndex: 23, price: 50),
            ],
            isExtended: false, panelPosition: 0, revealTick: 0, period: .m3,
            lineSubType: .segment, lineStyle: .solid, thickness: 1, colorToken: .blue, labelMode: .hidden
        )
        let closeVisible = wTool.isVisible(drawing: wClose, mapper: m)
        let pA1 = Self.point(for: wClose.anchors[1], mapper: m)
        let pA2 = Self.point(for: wClose.anchors[2], mapper: m)
        let nearA1 = CGPoint(x: pA1.x + 2, y: pA1.y)
        let nearA2 = CGPoint(x: pA2.x - 2, y: pA2.y)
        #expect(DrawingNodeGeometry.hitTestNode(
            point: nearA1, drawing: wClose, mapper: m, isVisible: closeVisible, maxAnchors: 3
        ) == 1)
        #expect(DrawingNodeGeometry.hitTestNode(
            point: nearA2, drawing: wClose, mapper: m, isVisible: closeVisible, maxAnchors: 3
        ) == 2)
    }

    @Test("多节点拖动：golden 跨 p2 翻转 0/1.0、同价/同 x 退化防线；wave 跨向反转与 p3 重算 9 档")
    func multiNodeDragFlipAndDegenerateGuards() throws {
        let m = Self.makeMapper(startIndex: 0, visibleCount: 40, minPrice: 0, maxPrice: 100)
        let e = Self.makeEngineWithBounds()
        let p = e.upperPanel.period

        // 1) GoldenRatioTool 拖动与边界
        let g = DrawingObject(
            id: "G-DRAG", toolType: .golden,
            anchors: [
                DrawingAnchor(period: p, candleIndex: 10, price: 30),
                DrawingAnchor(period: p, candleIndex: 25, price: 70),
            ],
            isExtended: false, panelPosition: 0, revealTick: 0, period: p,
            lineSubType: .segment, lineStyle: .solid, thickness: 1, colorToken: .orange, labelMode: .right
        )
        #expect(e.appendDrawing(g) == true)
        let gTool = GoldenRatioTool()

        // 1a) 拖 p1 跨过 p2.price (30 → 90 > 70)：0 永远在 p1，0.618 方向翻转（90 - 0.618*20 = 77.64）
        let gCrossed = try #require(DrawingNodeDrag.draggedAnchor(
            drawing: g, anchorIndex: 0, translation: CGPoint(x: 0, y: -180), mapper: m, tool: gTool
        ))
        #expect(gCrossed.price > 70)
        #expect(e.updateDrawingAnchor(id: g.id, anchorIndex: 0, anchor: gCrossed) == true)
        let updatedG = try #require(e.drawings.first { $0.id == g.id })
        let geomFlipped = try #require(GoldenRatioTool.visibleGeometry(for: updatedG, mapper: m))
        #expect(geomFlipped.lines.first { $0.ratio == 0.0 }?.price == gCrossed.price)
        #expect(geomFlipped.lines.first { $0.ratio == 1.0 }?.price == 70)

        // 1b) 拖 p1 到与 p2 精确同价 (70)：draggedAnchor fail-closed 返回 nil，旧线保持可见
        let dyToSamePrice = (updatedG.anchors[0].price - 70) * Double(Self.frame.height) / 100.0
        #expect(DrawingNodeDrag.draggedAnchor(
            drawing: updatedG, anchorIndex: 0,
            translation: CGPoint(x: 0, y: CGFloat(dyToSamePrice)),
            mapper: m, tool: gTool
        ) == nil)
        #expect(gTool.isVisible(drawing: updatedG, mapper: m) == true)

        // 1c) .segment 下纯横拖 p1 到 p2.candleIndex (25)：被 clampIndex 夹回合法邻位 (24)
        let dxToSameIndex = CGFloat((25 - updatedG.anchors[0].candleIndex) * 10)
        let clampedX = try #require(DrawingNodeDrag.draggedAnchor(
            drawing: updatedG, anchorIndex: 0,
            translation: CGPoint(x: dxToSameIndex, y: 0),
            mapper: m, tool: gTool
        ))
        #expect(clampedX.candleIndex != 25)
        #expect(DrawingNodeDrag.producesRealNode(
            anchor: clampedX, in: updatedG, anchorIndex: 0, mapper: m, tool: gTool
        ) == true)

        // 2) WaveRulerTool 拖动 p1 / p2 / p3
        let w = DrawingObject(
            id: "W-DRAG", toolType: .wave,
            anchors: [
                DrawingAnchor(period: p, candleIndex: 5, price: 30),
                DrawingAnchor(period: p, candleIndex: 12, price: 50),
                DrawingAnchor(period: p, candleIndex: 18, price: 40),
            ],
            isExtended: false, panelPosition: 0, revealTick: 0, period: p,
            lineSubType: .segment, lineStyle: .solid, thickness: 1, colorToken: .blue, labelMode: .right
        )
        #expect(e.appendDrawing(w) == true)
        let wTool = WaveRulerTool()

        // 2a) 拖 p1 到 p2.price (30 → 50，零幅第一浪) → fail-closed nil
        let dyToWaveZero = (30.0 - 50.0) * Double(Self.frame.height) / 100.0 // 注意上移 y 为负
        #expect(DrawingNodeDrag.draggedAnchor(
            drawing: w, anchorIndex: 0,
            translation: CGPoint(x: 0, y: CGFloat(dyToWaveZero)),
            mapper: m, tool: wTool
        ) == nil)

        // 2b) 拖 p2 下穿 p1 (50 → 20 < 30)：第一浪向下，1.0 档落到 40 + (20-30)*1 = 30
        let wDown = try #require(DrawingNodeDrag.draggedAnchor(
            drawing: w, anchorIndex: 1,
            translation: CGPoint(x: 0, y: 90), // +90pt -> -30 price
            mapper: m, tool: wTool
        ))
        #expect(e.updateDrawingAnchor(id: w.id, anchorIndex: 1, anchor: wDown) == true)
        let afterP2 = try #require(e.drawings.first { $0.id == w.id })
        let geomDown = try #require(WaveRulerTool.visibleGeometry(for: afterP2, mapper: m))
        let deltaDown = wDown.price - 30.0
        #expect(deltaDown < 0)
        #expect(abs((geomDown.lines.first { $0.ratio == 1.0 }?.price ?? 0) - (40.0 + deltaDown)) < 1e-6)

        // 2c) 拖 p3 平移 0 基准 (40 → 60)：全部 9 档以新 p3.price 为 0 重算
        let wMovedP3 = try #require(DrawingNodeDrag.draggedAnchor(
            drawing: afterP2, anchorIndex: 2,
            translation: CGPoint(x: 20, y: -60), // +2 candles, +20 price
            mapper: m, tool: wTool
        ))
        #expect(e.updateDrawingAnchor(id: w.id, anchorIndex: 2, anchor: wMovedP3) == true)
        let afterP3 = try #require(e.drawings.first { $0.id == w.id })
        let geomP3 = try #require(WaveRulerTool.visibleGeometry(for: afterP3, mapper: m))
        #expect(geomP3.lines.first { $0.ratio == 0.0 }?.price == wMovedP3.price)
        #expect(abs((geomP3.lines.first { $0.ratio == 2.0 }?.price ?? 0) - (wMovedP3.price + deltaDown * 2.0)) < 1e-6)
    }

    @Test("同周期不变量：未成形 pending 切周期清空保留工具；已提交 .m60 迁至另一面板")
    func samePeriodInvariantAndPeriodSwitchMigration() throws {
        // Part 1: .golden 1 锚未成形切周期
        do {
            let (e, _) = TrainingEngineInteractionTests.engineMultiPeriod()
            e.recordRenderBounds(Self.frame, panel: .upper)
            e.recordRenderBounds(Self.frame, panel: .lower)
            e.beginDrawingSession(tool: .golden)
            #expect(e.upperPanel.period == .m60)
            e.drawingSession.addAnchor(DrawingAnchor(period: .m60, candleIndex: 0, price: 10), panel: .upper)
            #expect(e.drawingSession.pendingAnchors.count == 1)

            e.switchPeriodCombo(direction: .toSmaller)
            #expect(e.upperPanel.period == .m15)
            #expect(e.lowerPanel.period == .m60)
            #expect(e.drawingSession.pendingAnchors.isEmpty)
            #expect(e.drawingSession.activeDrawingTool == .golden)
        }

        // Part 2: .wave 2 锚未成形切周期
        do {
            let (e, _) = TrainingEngineInteractionTests.engineMultiPeriod()
            e.recordRenderBounds(Self.frame, panel: .upper)
            e.recordRenderBounds(Self.frame, panel: .lower)
            e.beginDrawingSession(tool: .wave)
            e.drawingSession.addAnchor(DrawingAnchor(period: .m60, candleIndex: 0, price: 10), panel: .upper)
            e.drawingSession.addAnchor(DrawingAnchor(period: .m60, candleIndex: 1, price: 11), panel: .upper)
            #expect(e.drawingSession.pendingAnchors.count == 2)

            e.switchPeriodCombo(direction: .toSmaller)
            #expect(e.upperPanel.period == .m15)
            #expect(e.drawingSession.pendingAnchors.isEmpty)
            #expect(e.drawingSession.activeDrawingTool == .wave)
        }

        // Part 3: 已提交 .m60 golden & wave 随 .m60 迁至 lowerPanel 渲染
        do {
            let (e, _) = TrainingEngineInteractionTests.engineMultiPeriod()
            let g60 = DrawingObject(
                id: "G-60", toolType: .golden,
                anchors: [DrawingAnchor(period: .m60, candleIndex: 0, price: 10),
                          DrawingAnchor(period: .m60, candleIndex: 1, price: 11)],
                isExtended: false, panelPosition: 0, revealTick: 0, period: .m60,
                lineSubType: .segment, lineStyle: .solid, thickness: 1, colorToken: .orange, labelMode: .right
            )
            let w60 = DrawingObject(
                id: "W-60", toolType: .wave,
                anchors: [DrawingAnchor(period: .m60, candleIndex: 0, price: 9.5),
                          DrawingAnchor(period: .m60, candleIndex: 1, price: 11),
                          DrawingAnchor(period: .m60, candleIndex: 2, price: 10)],
                isExtended: false, panelPosition: 0, revealTick: 0, period: .m60,
                lineSubType: .segment, lineStyle: .solid, thickness: 1, colorToken: .blue, labelMode: .right
            )
            #expect(e.appendDrawing(g60) == true)
            #expect(e.appendDrawing(w60) == true)
            #expect(e.drawings.filter { $0.period == e.upperPanel.period }.count == 2)
            #expect(e.drawings.filter { $0.period == e.lowerPanel.period }.isEmpty)

            e.switchPeriodCombo(direction: .toSmaller)
            #expect(e.upperPanel.period == .m15)
            #expect(e.lowerPanel.period == .m60)
            #expect(e.drawings.filter { $0.period == e.upperPanel.period }.isEmpty)
            #expect(e.drawings.filter { $0.period == e.lowerPanel.period }.count == 2)
        }
    }

    @Test("样式生命周期：默认 .straight+.left 提交成 .segment+.left 不污染 defaultStyle；切 .ray 成功、.straight 被拒、普通删除可 undo")
    func styleLifecycleProjectionSwitchDeleteAndUndo() throws {
        let e = Self.makeEngineWithBounds()
        let m = Self.makeMapper(startIndex: 0, visibleCount: 40)
        e.drawingSession.setViewportMapper(m, panel: .upper)
        let p = e.upperPanel.period

        // 续局 fallback 默认 .straight + .left（选具体工具前注入）
        var fallback = DrawingDefaultStyle()
        fallback.lineSubType = .straight
        fallback.labelMode = .left
        e.drawingSession.setDefaultStyle(fallback)

        // 切到 .golden 并落 2 锚提交
        e.beginDrawingSession(tool: .golden)
        #expect(e.drawingSession.defaultStyle.lineSubType == .straight)
        #expect(e.drawingSession.defaultStyle.labelMode == .left)
        e.drawingSession.addAnchor(DrawingAnchor(period: p, candleIndex: 5, price: 20), panel: .upper)
        e.drawingSession.addAnchor(DrawingAnchor(period: p, candleIndex: 20, price: 80), panel: .upper)
        DrawingEditRouter.commitPendingAndSelect(panel: .upper, mapper: m, engine: e)

        // 自动选中 + 投影成 .segment + .left + 不污染 golden 规范 .straight + D174 2A 直拖前条件已通
        #expect(e.drawings.count == 1)
        let committed = e.drawings[0]
        #expect(committed.toolType == .golden)
        #expect(committed.lineSubType == .segment)
        #expect(committed.isExtended == false)
        #expect(committed.labelMode == .left)
        #expect(e.drawingSession.selectedDrawingID == committed.id)
        #expect(e.drawingSession.mode == .draw)
        #expect(e.drawingSession.defaultStyle.lineSubType == .straight)
        #expect(DrawingEditRouter.nodeDragPreconditions(engine: e, panel: .upper, point: CGPoint(x: 50, y: 240)) == true)

        // D174 2A：画完立刻直接在 .draw 模式拖动节点 0 无需先切选择态
        let draggedInDrawMode = try #require(DrawingNodeDrag.draggedAnchor(
            drawing: committed, anchorIndex: 0, translation: CGPoint(x: 10, y: -30), mapper: m, tool: GoldenRatioTool()
        ))
        #expect(e.updateDrawingAnchor(id: committed.id, anchorIndex: 0, anchor: draggedInDrawMode) == true)
        #expect(e.drawings[0].anchors[0] == draggedInDrawMode)

        // 选中线切至 .ray 成功，再强改 .straight 被拒，删除走普通二选一 + undo 恢复
        var rayStyle = DrawingEditRouter.panelStyle(engine: e)
        rayStyle.lineSubType = .ray
        #expect(DrawingEditRouter.applyStyle(rayStyle, engine: e) == true)
        #expect(e.drawings[0].lineSubType == .ray)
        #expect(e.drawings[0].isExtended == true)

        var badStyle = rayStyle
        badStyle.lineSubType = .straight
        #expect(DrawingEditRouter.applyStyle(badStyle, engine: e) == false)
        #expect(e.drawings[0].lineSubType == .ray)

        #expect(DrawingEditRouter.shouldOfferSingleNodeDelete(engine: e) == false)
        #expect(DrawingEditRouter.deleteSelected(engine: e) == true)
        #expect(e.drawings.isEmpty)
        #expect(DrawingEditRouter.undo(engine: e) == true)
        #expect(e.drawings.count == 1)
        #expect(e.drawings[0].id == committed.id)
    }

    @Test("D174 3A：每种工具在本局内独立记忆上次设置（无论是否画线、退出再开仍恢复、跨工具撤销不互覆）")
    func perToolStyleMemoryWithinSession() throws {
        let e = Self.makeEngineWithBounds()
        let m = Self.makeMapper(startIndex: 0, visibleCount: 40)
        e.drawingSession.setViewportMapper(m, panel: .upper)
        let p = e.upperPanel.period

        // 1) 在 .horizontal 下修改样式并画一条
        e.beginDrawingSession(tool: .horizontal)
        DrawingEditRouter.applyPanelStyleMutation({ s in
            s.lineSubType = .ray
            s.lineStyle = .dash1
            s.thickness = 3
            s.colorToken = .cyan
            s.labelMode = .right
        }, engine: e)
        e.drawingSession.addAnchor(DrawingAnchor(period: p, candleIndex: 5, price: 30), panel: .upper)
        DrawingEditRouter.commitPendingAndSelect(panel: .upper, mapper: m, engine: e)

        // 2) 切到 .trend 修改样式（故意不画线），再切到 .golden 修改样式（画线后触发一次 undo 隔离测试）
        e.beginDrawingSession(tool: .trend)
        #expect(e.drawingSession.defaultStyle.lineSubType == .straight) // 新工具不继承水平线的 .ray/.cyan
        #expect(e.drawingSession.defaultStyle.colorToken == .orange)
        DrawingEditRouter.applyPanelStyleMutation({ s in
            s.lineSubType = .segment
            s.lineStyle = .dash2
            s.thickness = 4
            s.colorToken = .purple
        }, engine: e)

        e.beginDrawingSession(tool: .golden)
        #expect(e.drawingSession.defaultStyle.colorToken == .orange)
        DrawingEditRouter.applyPanelStyleMutation({ s in
            s.lineSubType = .ray
            s.colorToken = .green
            s.labelMode = .right
        }, engine: e)
        e.drawingSession.addAnchor(DrawingAnchor(period: p, candleIndex: 10, price: 20), panel: .upper)
        e.drawingSession.addAnchor(DrawingAnchor(period: p, candleIndex: 20, price: 60), panel: .upper)
        DrawingEditRouter.commitPendingAndSelect(panel: .upper, mapper: m, engine: e)
        // 在已选中新黄金率下改颜色（入同一撤销动作）
        DrawingEditRouter.applyPanelStyleMutation({ $0.colorToken = .blue }, engine: e)
        #expect(e.drawingSession.defaultStyle.colorToken == .blue)
        #expect(e.drawings.last?.colorToken == .blue)

        // 切到 .trend 再撤回上一步：undo 仅恢复 .golden 的 colorToken (.green → 不会覆写 .trend 的 .purple)
        e.beginDrawingSession(tool: .trend)
        #expect(e.drawingSession.defaultStyle.colorToken == .purple)
        #expect(DrawingEditRouter.undo(engine: e) == true)
        #expect(e.drawingSession.defaultStyle.colorToken == .purple)
        #expect(e.drawings.last?.colorToken == .green)

        // 3) 关闭画线再重新打开并依次切换各工具，全部记忆值精准保留
        e.toggleDrawingMode()
        #expect(e.drawingSession.drawingModeActive == false)
        e.beginDrawingSession(tool: .horizontal)
        #expect(e.drawingSession.defaultStyle.lineSubType == .ray)
        #expect(e.drawingSession.defaultStyle.lineStyle == .dash1)
        #expect(e.drawingSession.defaultStyle.thickness == 3)
        #expect(e.drawingSession.defaultStyle.colorToken == .cyan)
        #expect(e.drawingSession.defaultStyle.labelMode == .right)

        e.beginDrawingSession(tool: .trend)
        #expect(e.drawingSession.defaultStyle.lineSubType == .segment)
        #expect(e.drawingSession.defaultStyle.lineStyle == .dash2)
        #expect(e.drawingSession.defaultStyle.thickness == 4)
        #expect(e.drawingSession.defaultStyle.colorToken == .purple)

        e.beginDrawingSession(tool: .golden)
        #expect(e.drawingSession.defaultStyle.colorToken == .green)
        #expect(e.drawingSession.defaultStyle.lineSubType == .ray)
    }

    @Test("D174 2A：拖动节点期间任意态均显示同心圆 ◎，.draw 态松手留在所拖节点，.select 态不污染单节点删除门")
    func draggedNodeTargetRingAcrossDrawAndSelectModes() throws {
        let e = Self.makeEngineWithBounds()
        let m = Self.makeMapper(startIndex: 0, visibleCount: 40)
        e.drawingSession.setViewportMapper(m, panel: .upper)
        let p = e.upperPanel.period
        let bounds = CGRect(x: 0, y: 0, width: 400, height: 300)

        // 1) .draw 态提交黄金率，默认末锚点 1 带 ◎
        e.beginDrawingSession(tool: .golden)
        let a0 = DrawingAnchor(period: p, candleIndex: 8, price: 25)
        let a1 = DrawingAnchor(period: p, candleIndex: 20, price: 55)
        e.drawingSession.addAnchor(a0, panel: .upper)
        e.drawingSession.addAnchor(a1, panel: .upper)
        DrawingEditRouter.commitPendingAndSelect(panel: .upper, mapper: m, engine: e)
        let golden = try #require(e.drawings.first)
        #expect(RenderStateBuilder.make(engine: e, panel: .upper, bounds: bounds).selectedNodeIndex == 1)

        // 2) .draw 态拖动节点 0：拖中 ◎=0，松手仍留在节点 0，不弹回 1
        let moved0 = DrawingAnchor(period: p, candleIndex: 9, price: 28)
        e.drawingSession.beginNodeDrag(
            .init(panel: .upper, drawingID: golden.id, anchorIndex: 0, grabPoint: .zero),
            payload: .single(moved0)
        )
        #expect(RenderStateBuilder.make(engine: e, panel: .upper, bounds: bounds).selectedNodeIndex == 0)
        e.drawingSession.endNodeDrag()
        _ = e.updateDrawingAnchor(id: golden.id, anchorIndex: 0, anchor: moved0)
        #expect(e.drawingSession.selectedNodeIndex == nil)
        #expect(RenderStateBuilder.make(engine: e, panel: .upper, bounds: bounds).selectedNodeIndex == 0)

        // 3) 开始下一条 pending 落锚时清 ◎；提交新线时焦点回到新线末锚
        e.drawingSession.addAnchor(DrawingAnchor(period: p, candleIndex: 25, price: 30), panel: .upper)
        #expect(RenderStateBuilder.make(engine: e, panel: .upper, bounds: bounds).selectedNodeIndex == nil)
        e.drawingSession.addAnchor(DrawingAnchor(period: p, candleIndex: 32, price: 65), panel: .upper)
        DrawingEditRouter.commitPendingAndSelect(panel: .upper, mapper: m, engine: e)
        #expect(RenderStateBuilder.make(engine: e, panel: .upper, bounds: bounds).selectedNodeIndex == 1)

        // 4) .select 态拖动节点 1：拖中 ◎=1 且 session.selectedNodeIndex 保持 nil，松手清空 ◎
        e.drawingSession.setMode(.select)
        e.drawingSession.setSelection(id: golden.id, panel: .upper)
        #expect(RenderStateBuilder.make(engine: e, panel: .upper, bounds: bounds).selectedNodeIndex == nil)
        e.drawingSession.beginNodeDrag(
            .init(panel: .upper, drawingID: golden.id, anchorIndex: 1, grabPoint: .zero),
            payload: .single(DrawingAnchor(period: p, candleIndex: 21, price: 58))
        )
        #expect(e.drawingSession.selectedNodeIndex == nil)
        #expect(RenderStateBuilder.make(engine: e, panel: .upper, bounds: bounds).selectedNodeIndex == 1)
        e.drawingSession.endNodeDrag()
        #expect(e.drawingSession.selectedNodeIndex == nil)
        #expect(RenderStateBuilder.make(engine: e, panel: .upper, bounds: bounds).selectedNodeIndex == nil)
    }
}
