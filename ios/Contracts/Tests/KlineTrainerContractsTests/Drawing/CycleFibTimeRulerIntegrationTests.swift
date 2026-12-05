// ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/CycleFibTimeRulerIntegrationTests.swift
// P2b 集成与 3 组硬举证（D176–D183）：
// 1) TrainingEngine.updateDrawingAnchors 6 道守卫 + D80 + 单条 .replaced 撤销；
// 2) DrawingNodeDrag.computePayload（.cycleSpacing 翻转/防退化、.translateAll 锚 0 出左缘与 k==1 离屏拖回、
//    .fib 整体平移、.timeRulerHorizontal 同价 + 防重合 + 实时 timeRulerDays）；
// 3) 4A .draw 直拖、locked 禁拖、空白处落 D32；
// 4) 三组硬举证：零迁移往返 / 同周期不变量（engineMultiPeriod + .toSmaller）/ finalize & pending & review 三路径持久化；
// 5) UIKit 端 ChartContainerView.Coordinator（#if canImport(UIKit)）无节点起手捕获、D32 空白拒捕、三处 .all 收尾兜底路径。

import Foundation
import CoreGraphics
import Testing
@testable import KlineTrainerContracts
#if canImport(UIKit)
import UIKit
#endif

@MainActor
@Suite("P2b 集成：updateDrawingAnchors、无节点拖线、时间尺实时天距与三组硬举证")
struct CycleFibTimeRulerIntegrationTests {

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

    private static func makeEngineWithBounds() -> TrainingEngine {
        let e = TrainingEngine.preview()
        e.recordRenderBounds(frame, panel: .upper)
        e.recordRenderBounds(frame, panel: .lower)
        return e
    }

    private static func makeCycle(
        id: String = "CYC-1",
        a0: Int = 10,
        a1: Int = 15,
        period: Period = .m60,
        locked: Bool = false
    ) -> DrawingObject {
        DrawingObject(
            id: id,
            toolType: .cycle,
            anchors: [
                DrawingAnchor(period: period, candleIndex: a0, price: 50),
                DrawingAnchor(period: period, candleIndex: a1, price: 50),
            ],
            isExtended: false,
            panelPosition: 0,
            revealTick: 0,
            period: period,
            lineSubType: .straight,
            lineStyle: .solid,
            thickness: 2,
            colorToken: .orange,
            labelMode: .show,
            locked: locked,
            fontSize: 13,
            textColorToken: .cyan
        )
    }

    private static func makeFib(
        id: String = "FIB-1",
        a0: Int = 10,
        period: Period = .m60,
        locked: Bool = false
    ) -> DrawingObject {
        DrawingObject(
            id: id,
            toolType: .fib,
            anchors: [DrawingAnchor(period: period, candleIndex: a0, price: 50)],
            isExtended: false,
            panelPosition: 0,
            revealTick: 0,
            period: period,
            lineSubType: .straight,
            lineStyle: .dash1,
            thickness: 1,
            colorToken: .blue,
            labelMode: .show,
            locked: locked,
            fontSize: 12,
            textColorToken: .yellow
        )
    }

    private static func makeRuler(
        id: String = "TR-1",
        a0: Int = 10,
        a1: Int = 20,
        price: Double = 50,
        period: Period = .m60,
        locked: Bool = false
    ) -> DrawingObject {
        DrawingObject(
            id: id,
            toolType: .timeRuler,
            anchors: [
                DrawingAnchor(period: period, candleIndex: a0, price: price),
                DrawingAnchor(period: period, candleIndex: a1, price: price),
            ],
            isExtended: false,
            panelPosition: 0,
            revealTick: 0,
            period: period,
            lineSubType: .straight,
            lineStyle: .solid,
            thickness: 2,
            colorToken: .red,
            labelMode: .hidden,
            locked: locked
        )
    }

    // MARK: - 1. TrainingEngine.updateDrawingAnchors 6 道守卫 + D80 + Undo/Redo

    @Test("D180：updateDrawingAnchors 六道守卫、D80 未变短路与单条 .replaced Undo/Redo")
    func updateDrawingAnchorsGuardsD80AndUndoRedo() throws {
        // ① 成功替换 + 逐字段保留 + 恰好 1 条撤销 + Undo/Redo 往返
        let e = Self.makeEngineWithBounds()
        let p = e.upperPanel.period
        let cyc = Self.makeCycle(id: "C1", a0: 5, a1: 10, period: p)
        e.beginDrawingSession(tool: .cycle)
        #expect(e.appendDrawing(cyc) == true)
        let revBefore = e.drawingsRevision
        let shifted = [
            DrawingAnchor(period: p, candleIndex: 8, price: 50),
            DrawingAnchor(period: p, candleIndex: 13, price: 50),
        ]

        // ⑥ D80：相同锚点传入返 true 且零副作用（revision 不变、不写空撤销）
        #expect(e.updateDrawingAnchors(id: "C1", anchors: cyc.anchors) == true)
        #expect(e.drawingsRevision == revBefore)

        // 真正替换：恰好 +1 revision，Undo/Redo 双锚同步回滚与重做
        #expect(e.updateDrawingAnchors(id: "C1", anchors: shifted) == true)
        #expect(e.drawingsRevision == revBefore + 1)
        #expect(e.drawings[0].anchors == shifted)
        #expect(e.canUndoDrawing == true)
        #expect(e.undoDrawing() == true)
        #expect(e.drawings[0].anchors == cyc.anchors)
        #expect(e.redoDrawing() == true)
        #expect(e.drawings[0].anchors == shifted)

        // ① 空/不存在 id；④ 长度不等；⑤ 跨周期 → 全拒且 revision 不变
        let revStable = e.drawingsRevision
        #expect(e.updateDrawingAnchors(id: "", anchors: shifted) == false)
        #expect(e.updateDrawingAnchors(id: "NO-SUCH", anchors: shifted) == false)
        #expect(e.updateDrawingAnchors(id: "C1", anchors: [shifted[0]]) == false)
        let crossPeriod = p == .daily ? Period.m60 : Period.daily
        #expect(e.updateDrawingAnchors(id: "C1", anchors: [
            shifted[0], DrawingAnchor(period: crossPeriod, candleIndex: 13, price: 50),
        ]) == false)
        #expect(e.drawingsRevision == revStable)

        // ② locked == true → 拒
        let locked = Self.makeCycle(id: "LOCKED", a0: 5, a1: 10, period: p, locked: true)
        e.injectDrawingsForTesting([locked])
        let revLocked = e.drawingsRevision
        #expect(e.updateDrawingAnchors(id: "LOCKED", anchors: shifted) == false)
        #expect(e.drawingsRevision == revLocked)

        // ②b 未实现工具 .ray → 拒
        let rayObj = DrawingObject(
            id: "RAY", toolType: .ray,
            anchors: [DrawingAnchor(period: p, candleIndex: 1, price: 20),
                      DrawingAnchor(period: p, candleIndex: 2, price: 25)],
            isExtended: false, panelPosition: 0, revealTick: 0, period: p
        )
        e.injectDrawingsForTesting([rayObj])
        #expect(e.updateDrawingAnchors(id: "RAY", anchors: shifted) == false)

        // ③ 未来枚举 / 未来未知字段 → 拒
        let rawFutureField = #"{"id":"F1","toolType":"cycle","anchors":[{"period":"3m","candleIndex":5,"price":50.0},{"period":"3m","candleIndex":10,"price":50.0}],"isExtended":false,"panelPosition":0,"revealTick":0,"period":"3m","futureKey":1}"#
        let eFuture = makeEngineWithLossy(try lossyFromRaw(rawFutureField))
        #expect(eFuture.updateDrawingAnchors(id: "F1", anchors: [
            DrawingAnchor(period: .m3, candleIndex: 8, price: 50),
            DrawingAnchor(period: .m3, candleIndex: 13, price: 50),
        ]) == false)

        let rawFutureEnum = #"{"id":"F2","toolType":"cycle","anchors":[{"period":"3m","candleIndex":5,"price":50.0},{"period":"3m","candleIndex":10,"price":50.0}],"isExtended":false,"panelPosition":0,"revealTick":0,"period":"3m","colorToken":"futureNeon"}"#
        let eFutureEnum = makeEngineWithLossy(try lossyFromRaw(rawFutureEnum))
        #expect(eFutureEnum.updateDrawingAnchors(id: "F2", anchors: [
            DrawingAnchor(period: .m3, candleIndex: 8, price: 50),
            DrawingAnchor(period: .m3, candleIndex: 13, price: 50),
        ]) == false)

        // ⓪ review 模式 → 拒
        let eReview = TrainingEngine.preview(mode: .review)
        eReview.injectDrawingsForTesting([cyc])
        #expect(eReview.updateDrawingAnchors(id: "C1", anchors: shifted) == false)
    }

    // MARK: - 2. DrawingNodeDrag.computePayload：周期线 / 斐波那契 / 时间尺

    @Test("CycleLineTool 拖线：.cycleSpacing 跨 anchor0 翻转且绝不 step==0；.translateAll 允许 anchor0 滑出左缘且保留 ≥1 线")
    func cycleLineDragModes() throws {
        let m = Self.makeMapper(startIndex: 0, visibleCount: 40) // vis [0, 39]
        let tool = CycleLineTool()
        let cyc = Self.makeCycle(a0: 10, a1: 15, period: .m60)

        // 1) .cycleSpacing 跨过 a0 翻转（dx = -70 -> -7 candles -> a1 = 8 < a0 = 10）
        let spacingOwner = DrawingSession.NodeDragOwner(
            panel: .upper, drawingID: cyc.id, anchorIndex: 1, grabPoint: .zero, mode: .cycleSpacing
        )
        let flipPayload = try #require(DrawingNodeDrag.computePayload(
            drawing: cyc, owner: spacingOwner, translation: CGPoint(x: -70, y: 0), mapper: m, tool: tool
        ))
        guard case .single(let flippedA1) = flipPayload else {
            Issue.record(".cycleSpacing 必须返回 .single"); return
        }
        #expect(flippedA1.candleIndex == 8)

        // 2) .cycleSpacing 刚好落到 a0 (10) → 自动退让 1 格，绝不产出 step == 0
        let antiZeroPayload = try #require(DrawingNodeDrag.computePayload(
            drawing: cyc, owner: spacingOwner, translation: CGPoint(x: -50, y: 0), mapper: m, tool: tool
        ))
        guard case .single(let nonZeroA1) = antiZeroPayload else {
            Issue.record(".cycleSpacing 必须返回 .single"); return
        }
        #expect(nonZeroA1.candleIndex != cyc.anchors[0].candleIndex)

        // 3) 端点特殊档：a0 在视口左边界 (0)，从 1 左拖 1 格落在 0 → +sign 出界或留 1，实际向左拖 (-10pt) sign=-1 越过 visMin，故退到 a0+1 = 1
        let edgeCyc = Self.makeCycle(a0: 0, a1: 5, period: .m60)
        let edgePayload = try #require(DrawingNodeDrag.computePayload(
            drawing: edgeCyc, owner: spacingOwner, translation: CGPoint(x: -50, y: 0), mapper: m, tool: tool
        ))
        guard case .single(let edgeA1) = edgePayload else { Issue.record("expected .single"); return }
        #expect(edgeA1.candleIndex == 1)

        // 4) .translateAll 向左狂拖 60 根（a0 滑出左缘变成负数），仍保持 ≥1 根生成的线落在视口内
        let translateOwner = DrawingSession.NodeDragOwner(
            panel: .upper, drawingID: cyc.id, anchorIndex: 0, grabPoint: .zero, mode: .translateAll
        )
        let shiftPayload = try #require(DrawingNodeDrag.computePayload(
            drawing: cyc, owner: translateOwner, translation: CGPoint(x: -600, y: 0), mapper: m, tool: tool
        ))
        guard case .all(let shiftedAnchors) = shiftPayload else {
            Issue.record(".cycle .translateAll 必须返回 .all"); return
        }
        #expect(shiftedAnchors[0].candleIndex < 0)
        #expect(shiftedAnchors[1].candleIndex - shiftedAnchors[0].candleIndex == 5)
        let shiftedObj = DrawingObject(
            id: cyc.id, toolType: .cycle, anchors: shiftedAnchors,
            isExtended: false, panelPosition: 0, period: .m60
        )
        #expect(tool.isVisible(drawing: shiftedObj, mapper: m) == true)

        // 5) k == 1 离屏恢复（a0 = 38, a1 = 42, k=1 在 x=420 出右缘，但 k=0 在 x=380，或反向向左延伸出其它线）
        let k1Off = Self.makeCycle(a0: 38, a1: 42, period: .m60)
        let role0 = CycleLineTool.hitRole(drawing: k1Off, point: CGPoint(x: 380, y: 150), mapper: m)
        #expect(role0 == .otherLine)
        let pullBack = try #require(DrawingNodeDrag.computePayload(
            drawing: k1Off, owner: translateOwner, translation: CGPoint(x: -40, y: 0), mapper: m, tool: tool
        ))
        guard case .all(let pulled) = pullBack else { Issue.record("expected .all"); return }
        #expect(pulled[0].candleIndex == 34 && pulled[1].candleIndex == 38)
    }

    @Test("FibonacciTimeTool .translateAll 整体平移：锚 0 出左缘仍有高阶线可见，单条 .replaced 撤销恢复")
    func fibTranslateAllAndUndo() throws {
        let m = Self.makeMapper(startIndex: 0, visibleCount: 40)
        let tool = FibonacciTimeTool()
        let e = Self.makeEngineWithBounds()
        let p = e.upperPanel.period
        let fib = Self.makeFib(id: "F1", a0: 5, period: p)
        e.beginDrawingSession(tool: .fib)
        #expect(e.appendDrawing(fib) == true)

        let owner = DrawingSession.NodeDragOwner(
            panel: .upper, drawingID: fib.id, anchorIndex: 0, grabPoint: .zero, mode: .translateAll
        )
        let payload = try #require(DrawingNodeDrag.computePayload(
            drawing: fib, owner: owner, translation: CGPoint(x: -100, y: 0), mapper: m, tool: tool
        ))
        guard case .single(let newA0) = payload else {
            Issue.record(".fib 单锚 .translateAll 应返回 .single"); return
        }
        #expect(newA0.candleIndex == -5)
        let movedFib = Self.makeFib(id: fib.id, a0: newA0.candleIndex, period: p)
        #expect(tool.isVisible(drawing: movedFib, mapper: m) == true)

        #expect(e.updateDrawingAnchor(id: fib.id, anchorIndex: 0, anchor: newA0) == true)
        #expect(e.undoDrawing() == true)
        #expect(e.drawings[0].anchors[0].candleIndex == 5)
    }

    @Test("TimeRulerTool .timeRulerHorizontal 拖动：双锚同步 price + 实时 RenderStateBuilder.timeRulerDays + D174 4A 直拖")
    func timeRulerDragLiveDaysAndDrawMode() throws {
        let m = Self.makeMapper(startIndex: 0, visibleCount: 40)
        let e = Self.makeEngineWithBounds()
        let p = e.upperPanel.period
        e.beginDrawingSession(tool: .timeRuler)
        e.drawingSession.setViewportMapper(m, panel: .upper)
        e.drawingSession.addAnchor(DrawingAnchor(period: p, candleIndex: 0, price: 40), panel: .upper)
        e.drawingSession.addAnchor(DrawingAnchor(period: p, candleIndex: 0, price: 75), panel: .upper)
        // 先验证不同价格在不同 index 落锚后的提交等高，另测试同根 fail-closed：
        e.drawingSession.discardPendingAnchors()

        let r0 = DrawingAnchor(period: p, candleIndex: 0, price: 40)
        let r1 = DrawingAnchor(period: p, candleIndex: 0, price: 75)
        e.drawingSession.addAnchor(r0, panel: .upper)
        e.drawingSession.addAnchor(r1, panel: .upper)
        DrawingEditRouter.commitPendingAndSelect(panel: .upper, mapper: m, engine: e)
        #expect(e.drawings.isEmpty) // 同根 fail-closed

        // 真正写入一条不同根（但 preview 只有 1 根 candle 在 0；改用 engineMultiPeriod 拥有多根 K 线）
        let (me, _) = TrainingEngineInteractionTests.engineMultiPeriod()
        me.recordRenderBounds(Self.frame, panel: .upper)
        me.recordRenderBounds(Self.frame, panel: .lower)
        let mp = me.upperPanel.period // .m60
        let ruler = Self.makeRuler(id: "R-LIVE", a0: 0, a1: 2, price: 10, period: mp)
        me.beginDrawingSession(tool: .timeRuler)
        #expect(me.appendDrawing(ruler) == true)
        me.drawingSession.setCommittedSelection(id: ruler.id, panel: .upper)

        // D174 4A：仍在 .draw 模式无 pending 且有选中线 → preconditions 为 true
        #expect(DrawingEditRouter.nodeDragPreconditions(engine: me, panel: .upper, point: .zero) == true)

        // 使用可测 mapper 对 anchorIndex == 1 做 .timeRulerHorizontal 拖动
        let bigMapper = Self.makeMapper(startIndex: 0, visibleCount: 40, minPrice: 5, maxPrice: 25)
        let owner1 = DrawingSession.NodeDragOwner(
            panel: .upper, drawingID: ruler.id, anchorIndex: 1, grabPoint: .zero, mode: .timeRulerHorizontal
        )
        let payload = try #require(DrawingNodeDrag.computePayload(
            drawing: ruler, owner: owner1, translation: CGPoint(x: 40, y: -30), mapper: bigMapper, tool: TimeRulerTool()
        ))
        guard case .all(let updatedAnchors) = payload else {
            Issue.record(".timeRulerHorizontal 必须返回 .all([a0, a1])"); return
        }
        #expect(updatedAnchors.count == 2)
        #expect(updatedAnchors[0].candleIndex == 0)
        #expect(updatedAnchors[1].candleIndex == 6)
        #expect(updatedAnchors[0].price == updatedAnchors[1].price)
        #expect(updatedAnchors[0].price > 10)

        // 拖中 override（beginNodeDrag）触发 RenderStateBuilder.make 实时计算 timeRulerDays
        me.drawingSession.beginNodeDrag(owner1, payload: payload)
        let dragState = RenderStateBuilder.make(engine: me, panel: .upper, bounds: Self.frame)
        let expectedDays = TimeRulerMetrics.estimatedDays(
            drawing: DrawingObject(id: ruler.id, toolType: .timeRuler, anchors: updatedAnchors,
                                   isExtended: false, panelPosition: 0, period: mp),
            period: mp,
            candles: me.allCandles[mp] ?? []
        )
        #expect(dragState.timeRulerDays[ruler.id] == expectedDays)
        me.drawingSession.endNodeDrag()
        #expect(me.updateDrawingAnchors(id: ruler.id, anchors: updatedAnchors) == true)
    }

    // MARK: - 3. 三组硬举证（零迁移往返 / 同周期不变量 / 三路径持久化）

    @Test("举证 1（零迁移往返）：LossyDrawingArray + PendingReplay 无损编解码，CONTRACT_VERSION == 1.18")
    func proof1_zeroMigrationRoundTrip() throws {
        #expect(CONTRACT_VERSION == "1.18")
        let objs = [
            Self.makeCycle(id: "Z-CYC", a0: 3, a1: 8, period: .daily),
            Self.makeFib(id: "Z-FIB", a0: 5, period: .weekly),
            Self.makeRuler(id: "Z-RUL", a0: 2, a1: 12, price: 42.5, period: .m60),
        ]
        let lossy = try LossyDrawingArray(drawings: objs)
        let encoded = try lossy.encoded()
        let decoded = try LossyDrawingArray.decode(encoded)
        #expect(decoded.drawings == objs)
        #expect(decoded.unknownRaw.isEmpty)

        let pending = PendingReplay(
            recordId: 7,
            trainingSetFilename: "demo.sqlite",
            globalTickIndex: 12,
            upperPeriod: .m60,
            lowerPeriod: .daily,
            positionData: Data(),
            cashBalance: 100_000,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: false),
            tradeOperations: [],
            lossy: decoded,
            startedAt: 1000,
            accumulatedCapital: 100_000,
            drawdown: DrawdownAccumulator(peakCapital: 100_000, maxDrawdown: 0)
        )
        let pendingData = try JSONEncoder().encode(pending)
        let decodedPending = try JSONDecoder().decode(PendingReplay.self, from: pendingData)
        #expect(decodedPending.lossy.drawings == objs)
    }

    @Test("举证 2（同周期不变量）：engineMultiPeriod + .toSmaller 后面板随行迁移且切周期作废进行中的拖动")
    func proof2_samePeriodInvariantAndPeriodSwitchCancelsDrag() {
        let (e, _) = TrainingEngineInteractionTests.engineMultiPeriod()
        e.recordRenderBounds(Self.frame, panel: .upper)
        e.recordRenderBounds(Self.frame, panel: .lower)
        let cyc = Self.makeCycle(id: "M60-CYC", a0: 0, a1: 2, period: .m60)
        let fib = Self.makeFib(id: "M60-FIB", a0: 0, period: .m60)
        let rul = Self.makeRuler(id: "M60-RUL", a0: 0, a1: 2, price: 10, period: .m60)
        #expect(e.appendDrawing(cyc) == true)
        #expect(e.appendDrawing(fib) == true)
        #expect(e.appendDrawing(rul) == true)

        e.toggleDrawingMode()
        e.drawingSession.setMode(.select)
        e.drawingSession.setSelection(id: cyc.id, panel: .upper)
        e.drawingSession.beginNodeDrag(
            .init(panel: .upper, drawingID: cyc.id, anchorIndex: 0, grabPoint: .zero, mode: .translateAll),
            payload: .all([
                DrawingAnchor(period: .m60, candleIndex: 1, price: 50),
                DrawingAnchor(period: .m60, candleIndex: 3, price: 50),
            ])
        )
        let revBefore = e.drawingsRevision
        e.switchPeriodCombo(direction: .toSmaller) // (.m60, .daily) -> (.m15, .m60)

        #expect(e.upperPanel.period == .m15)
        #expect(e.lowerPanel.period == .m60)
        #expect(e.drawingSession.nodeDragOwner == nil)
        #expect(e.drawingSession.nodeDragPayload == nil)
        #expect(e.drawingsRevision == revBefore)
        let upperVis = RenderStateBuilder.visibleDrawings(engine: e, panel: .upper, tick: e.tick.globalTickIndex)
        let lowerVis = RenderStateBuilder.visibleDrawings(engine: e, panel: .lower, tick: e.tick.globalTickIndex)
        #expect(upperVis.isEmpty)
        #expect(Set(lowerVis.map(\.id)) == ["M60-CYC", "M60-FIB", "M60-RUL"])
    }

    @Test("举证 3（三路径持久化）：finalize、pending 与 review 三条持久化链路对三工具无损落库")
    func proof3_threePersistencePaths() throws {
        let period: Period = .m60
        let objs = [
            Self.makeCycle(id: "P-CYC", a0: 2, a1: 6, period: period),
            Self.makeFib(id: "P-FIB", a0: 3, period: period),
            Self.makeRuler(id: "P-RUL", a0: 4, a1: 9, price: 15, period: period),
        ]

        // 1) Finalize：TrainingRecord 经 InMemoryRecordRepository 写入并加载
        let records = InMemoryRecordRepository()
        let recId = try records.insertRecord(
            TrainingRecord(
                id: nil, trainingSetFilename: "s.sqlite", createdAt: 1,
                stockCode: "600000", stockName: "PF", startYear: 2024, startMonth: 1,
                totalCapital: 100_000, profit: 0, returnRate: 0, maxDrawdown: 0,
                buyCount: 0, sellCount: 0,
                feeSnapshot: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: false),
                finalTick: 10
            ),
            ops: [],
            drawings: objs
        )
        let (_, _, loadedDrawings) = try records.loadRecordBundle(id: recId)
        #expect(loadedDrawings == objs)

        // 2) Pending：InMemoryPendingReplayRepository saveReplay / loadReplay 无损恢复
        let pendingRepo = InMemoryPendingReplayRepository()
        let snapshot = PendingReplay(
            recordId: recId, trainingSetFilename: "s.sqlite", globalTickIndex: 10,
            upperPeriod: .m60, lowerPeriod: .daily, positionData: Data(),
            cashBalance: 100_000,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: false),
            tradeOperations: [],
            lossy: try LossyDrawingArray(drawings: objs),
            startedAt: 100, accumulatedCapital: 100_000,
            drawdown: DrawdownAccumulator(peakCapital: 100_000, maxDrawdown: 0)
        )
        try pendingRepo.saveReplay(snapshot)
        let reloadedPending = try #require(try pendingRepo.loadReplay())
        #expect(reloadedPending.lossy.drawings == objs)

        // 3) Review：appendReviewDrawing → loadedReviewLossy.reconciled 编码往返
        let reviewEngine = TrainingEngine.preview(mode: .review)
        reviewEngine.injectDrawingsForTesting([])
        for d in objs {
            #expect(reviewEngine.appendReviewDrawing(d) == true)
        }
        #expect(reviewEngine.reviewDrawings == objs)
        let merged = try reviewEngine.loadedReviewLossy.reconciled(currentKnown: reviewEngine.reviewDrawings)
        let redecodedReview = try LossyDrawingArray.decode(try merged.encoded())
        #expect(redecodedReview.drawings == objs)
    }
}

#if canImport(UIKit)
@MainActor
@Suite("P2b UIKit 集成：无节点/时间尺手势分流、D32 空白回退与三处 .all 收尾兜底路径")
struct CycleFibTimeRulerUIKitTests {

    private static let bounds = CGRect(x: 0, y: 0, width: 400, height: 300)

    private static func makeRig(
        drawing: DrawingObject,
        mode: DrawingSession.DrawingSessionMode = .select,
        rebuild: Bool = true,
        engine injectedEngine: TrainingEngine? = nil
    ) -> (engine: TrainingEngine, coordinator: ChartContainerView.Coordinator, view: KLineView) {
        let engine = injectedEngine ?? TrainingEngineInteractionTests.engineMultiPeriod().0
        engine.injectDrawingsForTesting([drawing])
        engine.beginDrawingSession(tool: drawing.toolType)
        engine.drawingSession.setMode(mode)
        if mode == .draw {
            engine.drawingSession.setCommittedSelection(id: drawing.id, panel: .upper)
        } else {
            engine.drawingSession.setSelection(id: drawing.id, panel: .upper)
        }
        let coordinator = ChartContainerView(panel: .upper, engine: engine).makeCoordinator()
        let view = KLineView(frame: bounds)
        coordinator.attach(to: view)
        if rebuild {
            coordinator.rebuildRenderState(bounds: bounds)
        }
        return (engine, coordinator, view)
    }

    @Test("UIKit 起手分流：.cycle 第 2 根→.cycleSpacing / 其它根→.translateAll；locked 拒拖；空白落 D32")
    func cycleHitRoleAndD32Fallback() {
        let (seededEngine, _) = TrainingEnginePanLinkageTests.makeEngine(count: 200, tick: 150)
        let period = seededEngine.upperPanel.period
        let cyc = DrawingObject(
            id: "UI-CYC", toolType: .cycle,
            anchors: [
                DrawingAnchor(period: period, candleIndex: 80, price: 10),
                DrawingAnchor(period: period, candleIndex: 92, price: 10),
            ],
            isExtended: false, panelPosition: 0, revealTick: 0, period: period,
            lineSubType: .straight, lineStyle: .solid, thickness: 2, colorToken: .orange, labelMode: .show
        )
        let (engine, coord, view) = Self.makeRig(drawing: cyc, mode: .draw, engine: seededEngine) // 同时验证 .draw 4A 直拖
        let mapper = CoordinateMapper(viewport: view.renderState.viewport, displayScale: view.traitCollection.displayScale)
        let yMid = mapper.viewport.mainChartFrame.midY
        let x2 = mapper.indexToX(92)
        let x3 = mapper.indexToX(104) // k = 2（其它竖线）

        // 1) 点第 2 根 → .cycleSpacing（anchorIndex == 1）
        coord.captureNodeDragCandidateForTesting(at: CGPoint(x: x2, y: yMid))
        #expect(coord.nodeDragCandidateForTesting?.mode == .cycleSpacing)
        #expect(coord.nodeDragCandidateForTesting?.anchorIndex == 1)
        #expect(coord.acceptNodeDragCandidateForTesting() == true)

        // 2) 点第 3 根 → .translateAll
        coord.captureNodeDragCandidateForTesting(at: CGPoint(x: x3, y: yMid))
        #expect(coord.nodeDragCandidateForTesting?.mode == .translateAll)
        #expect(coord.acceptNodeDragCandidateForTesting() == true)

        // 3) 空白间隙处 → nil → D32 平移/缩放（acceptNodeDragCandidate == false）
        let blankX = (mapper.indexToX(80) + x2) / 2
        #expect(abs(blankX - mapper.indexToX(80)) > 12 && abs(blankX - x2) > 12)
        coord.captureNodeDragCandidateForTesting(at: CGPoint(x: blankX, y: yMid))
        #expect(coord.nodeDragCandidateForTesting == nil)
        #expect(coord.acceptNodeDragCandidateForTesting() == false)

        // 4) 锁定态 → 拒拖（preconditions == false）
        engine.drawingSession.setMode(.select)
        #expect(engine.setDrawingLocked(id: cyc.id, locked: true) == true)
        coord.captureNodeDragCandidateForTesting(at: CGPoint(x: x2, y: yMid))
        #expect(coord.nodeDragCandidateForTesting == nil)
        #expect(coord.acceptNodeDragCandidateForTesting() == false)
    }

    @Test("三处 .all 收尾兜底路径回归：timeRuler 拖 anchorIndex==1 与 cycle translateAll 均写入完整 nodeDragPayload")
    func threeAllPayloadFallbackPaths() throws {
        // 1) finalized (stale owner) + 2) .ended ?? + 3) ownedButGeometryUnavailable：
        // 直接注入 anchorIndex == 1 的 .timeRulerHorizontal 与 .cycle .translateAll 的 .all 载荷，
        // 证明收尾读的是完整 session.nodeDragPayload（绝不误用只取首锚的 nodeDragCurrent）。
        let ruler = DrawingObject(
            id: "UI-TR", toolType: .timeRuler,
            anchors: [
                DrawingAnchor(period: .m60, candleIndex: 2, price: 10),
                DrawingAnchor(period: .m60, candleIndex: 6, price: 10),
            ],
            isExtended: false, panelPosition: 0, revealTick: 0, period: .m60
        )
        let cyc = DrawingObject(
            id: "UI-CYC-FALLBACK", toolType: .cycle,
            anchors: [
                DrawingAnchor(period: .m60, candleIndex: 1, price: 10),
                DrawingAnchor(period: .m60, candleIndex: 4, price: 10),
            ],
            isExtended: false, panelPosition: 0, revealTick: 0, period: .m60
        )

        // 路径 A：.ownedButGeometryUnavailable（view.renderState 仍为 .empty / candleStep == 0）
        do {
            let (e, coord, view) = Self.makeRig(drawing: ruler, rebuild: false)
            let owner = DrawingSession.NodeDragOwner(
                panel: .upper, drawingID: ruler.id, anchorIndex: 1, grabPoint: .zero, mode: .timeRulerHorizontal
            )
            let allAnchors = [
                DrawingAnchor(period: .m60, candleIndex: 2, price: 15),
                DrawingAnchor(period: .m60, candleIndex: 8, price: 15),
            ]
            e.drawingSession.beginNodeDrag(owner, payload: .all(allAnchors))
            withExtendedLifetime(view) {
                coord.handleNodeDragForTesting(translation: CGPoint(x: 9999, y: 9999), phase: .ended)
            }
            #expect(e.drawingSession.nodeDragOwner == nil)
            #expect(e.drawings[0].anchors == allAnchors)
        }

        // 路径 B：.ended 中 `?? session.nodeDragPayload` 回退（NaN 位移使 computePayload 无法产出时退回旧 payload）
        do {
            let (e, coord, view) = Self.makeRig(drawing: ruler)
            let owner = DrawingSession.NodeDragOwner(
                panel: .upper, drawingID: ruler.id, anchorIndex: 1, grabPoint: .zero, mode: .timeRulerHorizontal
            )
            let fallbackAnchors = [
                DrawingAnchor(period: .m60, candleIndex: 2, price: 14),
                DrawingAnchor(period: .m60, candleIndex: 9, price: 14),
            ]
            e.drawingSession.beginNodeDrag(owner, payload: .all(fallbackAnchors))
            withExtendedLifetime(view) {
                coord.handleNodeDragForTesting(translation: CGPoint(x: CGFloat.nan, y: 0), phase: .ended)
            }
            #expect(e.drawingSession.nodeDragOwner == nil)
            #expect(e.drawings[0].anchors == fallbackAnchors)
        }

        // 路径 C：.finalized（归属不符 → activeNodeDrag 调 finalizeNodeDragInPlace 收掉旧 .cycle .translateAll）
        do {
            let otherRuler = DrawingObject(
                id: "UI-OTHER", toolType: .timeRuler,
                anchors: [
                    DrawingAnchor(period: .m60, candleIndex: 10, price: 12),
                    DrawingAnchor(period: .m60, candleIndex: 15, price: 12),
                ],
                isExtended: false, panelPosition: 0, revealTick: 0, period: .m60
            )
            let (e, coord, view) = Self.makeRig(drawing: cyc)
            e.injectDrawingsForTesting([cyc, otherRuler])
            // 先切 selectedDrawingID 再 begin staleOwner，构造归属不符的陈旧槽
            e.drawingSession.setSelection(id: otherRuler.id, panel: .upper)
            let staleOwner = DrawingSession.NodeDragOwner(
                panel: .upper, drawingID: cyc.id, anchorIndex: 0, grabPoint: .zero, mode: .translateAll
            )
            let shiftedCyc = [
                DrawingAnchor(period: .m60, candleIndex: 3, price: 10),
                DrawingAnchor(period: .m60, candleIndex: 6, price: 10),
            ]
            e.drawingSession.beginNodeDrag(staleOwner, payload: .all(shiftedCyc))
            withExtendedLifetime(view) {
                coord.handleNodeDragForTesting(translation: .zero, phase: .ended)
            }
            #expect(e.drawingSession.nodeDragOwner == nil)
            #expect(e.drawings.first(where: { $0.id == cyc.id })?.anchors == shiftedCyc)
        }
    }
}
#endif
