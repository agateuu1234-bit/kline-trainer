// ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingCommitRouteTests.swift
// Spec: docs/superpowers/specs/2026-08-12-drawing-tools-P1b-autoselect-design.md §3 / §4 / §5
// ⚠️ 本文件**刻意不是** UIKit-gated：D85 把整段「尝试提交」从 ChartContainerView 搬进
//    DrawingEditRouter 的全部收益就在这里 —— 16 条变异里 15 条能在 host 上拿到真证据。
import Testing
import CoreGraphics
@testable import KlineTrainerContracts

@Suite("D83/D84/D85：提交路由 —— 落库与选中处置")
@MainActor
struct DrawingCommitRouteTests {

    /// 主图 x ∈ [0,100]、价格区间 [0,100]、candleStep 10 → index 0..<10 在图内，index ≥ 10 越右缘。
    static func mapper(priceMin: Double = 0, priceMax: Double = 100) -> CoordinateMapper {
        CoordinateMapper(
            viewport: ChartViewport(startIndex: 0, visibleCount: 10, pixelShift: 0,
                                    geometry: ChartGeometry(candleStep: 10, candleWidth: 8, gap: 2),
                                    priceRange: PriceRange(min: priceMin, max: priceMax),
                                    mainChartFrame: CGRect(x: 0, y: 0, width: 100, height: 100)),
            displayScale: 2)
    }

    /// 造「训练态 + 会话已开 + 画线态」的引擎。
    static func drawingEngine(mode: TrainingMode = .normal) -> TrainingEngine {
        let e = TrainingEngine.preview(mode: mode)
        e.toggleDrawingMode()
        #expect(e.drawingSession.drawingModeActive == true)
        #expect(e.drawingSession.mode == .draw)
        return e
    }

    /// 造一条**属于上面板**的候选线（period 取上面板当前周期；revealTick 由 routeDrawingCommit 盖）。
    static func upperCandidate(_ e: TrainingEngine, id: String, price: Double = 50,
                               candleIndex: Int = 0) -> DrawingObject {
        makeStyledHLine(id: id, revealTick: 0, period: e.upperPanel.period,
                        candleIndex: candleIndex, price: price)
    }

    // ── P1 的内层版（正向档：健康输入必须被放行，spec §7.1）──

    @Test("内层正向：健康候选线 → 落库 + 选中**就是它**（断言等于新那条的 id）")
    func innerGrantsSelectionOnHealthyCommit() {
        let e = Self.drawingEngine()
        let before = e.drawings.count
        let d = Self.upperCandidate(e, id: "N1")
        DrawingEditRouter.routeAndSelect(d, panel: .upper, engine: e)
        #expect(e.drawings.count == before + 1)
        #expect(e.drawingSession.selectedDrawingID == "N1")
        #expect(e.drawingSession.selectedPanel == .upper)
    }

    @Test("内层正向：连落两条 → 选中**转移**到第二条（== id2 且 != id1）")
    func innerTransfersSelectionToSecond() {
        let e = Self.drawingEngine()
        DrawingEditRouter.routeAndSelect(Self.upperCandidate(e, id: "N1"), panel: .upper, engine: e)
        DrawingEditRouter.routeAndSelect(Self.upperCandidate(e, id: "N2", price: 60),
                                         panel: .upper, engine: e)
        #expect(e.drawings.count == 2)
        #expect(e.drawingSession.selectedDrawingID == "N2")
        #expect(e.drawingSession.selectedDrawingID != "N1")
    }

    // ── P5 复盘自动选中：.review 提交落入 reviewDrawings 并以 .review 层自动选中（不碰 drawings）──

    @Test("P5：复盘下走一次提交 → reviewDrawings 递增且以 .review 层自动选中（不动原训练线）")
    func reviewLandsLineButNeverSelects() {
        let e = Self.drawingEngine(mode: .review)
        #expect(e.flow.mode == .review)
        let before = e.reviewDrawings.count
        let d = Self.upperCandidate(e, id: "R1")
        DrawingEditRouter.routeAndSelect(d, panel: .upper, engine: e)
        #expect(e.reviewDrawings.count == before + 1)
        #expect(e.drawings.isEmpty)
        #expect(e.drawingSession.selectedDrawingID == "R1")
        #expect(e.drawingSession.selectedPanel == .upper)
        #expect(e.drawingSession.selectedLayer == .review)
    }

    // ── D83 合取项 ①：id 碰撞（出口 e）。**只能经内层构造**（外层的 commitPending 生成全新 UUID）──

    @Test("M5a 的档 / 出口 e：提交前已存在同 id 的老线 → 落库被拒，选中**保持 nil**（绝不选中那条老线）")
    func idCollisionNeverSelectsStaleLine() {
        let e = Self.drawingEngine()
        // 先塞一条同 id 的**老线**，它本来就在可见集合里
        #expect(e.appendDrawing(Self.upperCandidate(e, id: "DUP", price: 40)) == true)
        #expect(e.drawingSession.selectedDrawingID == nil)
        let before = e.drawings.count

        DrawingEditRouter.routeAndSelect(Self.upperCandidate(e, id: "DUP", price: 70),
                                         panel: .upper, engine: e)

        #expect(e.drawings.count == before, "appendDrawing 的 !contains(id) 门应当拒收本次新线")
        #expect(e.drawingSession.selectedDrawingID == nil,
                "只判『提交后在可见集合里』会选中那条陈旧的老线 —— D37 的陷阱原样复现")
    }

    // ── D83 合取项 ②：出口 f（落库成功但不属于本面板）。合取项 ② 唯一的判别力来源 ──

    @Test("N-lock-5 / 出口 f：落库**成功**但该线不属于被点面板 → **不授予选中**")
    func landsButDoesNotBelongToPanelSoNoSelection() {
        let e = Self.drawingEngine()
        #expect(e.upperPanel.period != e.lowerPanel.period, "preview 上下面板周期必须不同，本档才成立")
        let before = e.drawings.count
        // period 取**下**面板的，却当作在**上**面板落的锚：
        //   · appendDrawing 放行（isPeriodConsistent 只比对象自身的锚与 period）
        //   · belongsToPanel(_, panel: .upper, …) 判 false → 不在 .upper 的可见集合里
        let d = makeStyledHLine(id: "F1", revealTick: 0, period: e.lowerPanel.period,
                                candleIndex: 0, price: 50)
        DrawingEditRouter.routeAndSelect(d, panel: .upper, engine: e)

        #expect(e.drawings.count == before + 1, "落库应当成功 —— 少了这条断言，删掉被测那句照样绿")
        #expect(e.drawingSession.selectedDrawingID == nil, "合取项 ② 失守：选中了一条不属于本面板的线")
    }

    // ── M6 的档：分支 2 必须**清空**既有选中（不是「不动」）──

    @Test("M6 的档：先有一个选中 → 下一次提交被拒（id 碰撞）→ 选中被**清空**")
    func rejectedCommitClearsExistingSelection() {
        let e = Self.drawingEngine()
        #expect(e.appendDrawing(Self.upperCandidate(e, id: "DUP", price: 40)) == true)
        e.drawingSession.setCommittedSelection(id: "DUP", panel: .upper)   // 先建立一个选中
        #expect(e.drawingSession.selectedDrawingID == "DUP")

        DrawingEditRouter.routeAndSelect(Self.upperCandidate(e, id: "DUP", price: 70),
                                         panel: .upper, engine: e)

        #expect(e.drawingSession.selectedDrawingID == nil, "被拒的提交留下了陈旧选中 —— D37 的陷阱")
        #expect(e.drawingSession.selectedPanel == nil, "二元组必须整体清（只清 id 会留下半个）")
    }

    // ── M5c 的档：第 ③ 步快照的顺序不是纸面约定 ──

    @Test("M5c 的档：wasPresent 必须是**提交前**的快照 —— 健康提交下它必为 false，选中才建立得起来")
    func snapshotTakenBeforeCommit() {
        let e = Self.drawingEngine()
        DrawingEditRouter.routeAndSelect(Self.upperCandidate(e, id: "S1"), panel: .upper, engine: e)
        #expect(e.drawingSession.selectedDrawingID == "S1",
                "把 wasPresent 挪到 routeDrawingCommit 之后 → 恒 true → 自动选中整体失效")
    }

    // ── 外层：P1 / P2 正向档（走完整六步）──

    @Test("P1：训练态 + 画线态 + 健康锚点 → 提交后选中 == 新那条的 id，落锚面板 == selectedPanel，drawings +1")
    func outerCommitSelectsTheNewLine() throws {
        let e = Self.drawingEngine()
        let before = e.drawings.count
        e.drawingSession.addAnchor(
            DrawingAnchor(period: e.upperPanel.period, candleIndex: 0, price: 50), panel: .upper)

        DrawingEditRouter.commitPendingAndSelect(panel: .upper, mapper: Self.mapper(), engine: e)

        #expect(e.drawings.count == before + 1)
        let newId = try #require(e.drawings.last?.id)
        #expect(e.drawingSession.selectedDrawingID == newId, "选中的必须**就是**刚提交那条")
        #expect(e.drawingSession.selectedPanel == .upper)
    }

    @Test("P2：连画两条 → 选中**转移**到第二条（== id2 且 != id1），drawings == 2")
    func outerSecondCommitTransfersSelection() throws {
        let e = Self.drawingEngine()
        e.drawingSession.addAnchor(
            DrawingAnchor(period: e.upperPanel.period, candleIndex: 0, price: 50), panel: .upper)
        DrawingEditRouter.commitPendingAndSelect(panel: .upper, mapper: Self.mapper(), engine: e)
        let id1 = try #require(e.drawingSession.selectedDrawingID)

        e.drawingSession.addAnchor(
            DrawingAnchor(period: e.upperPanel.period, candleIndex: 1, price: 60), panel: .upper)
        DrawingEditRouter.commitPendingAndSelect(panel: .upper, mapper: Self.mapper(), engine: e)

        #expect(e.drawings.count == 2)
        let id2 = try #require(e.drawingSession.selectedDrawingID)
        #expect(id2 != id1, "选中没有转移到第二条")
        #expect(e.drawings.last?.id == id2)
    }

    @Test("画线态**不退出**：连续画线（D38）—— 两次提交之后仍是 .draw 且工具没变")
    func outerKeepsDrawingSessionAlive() {
        let e = Self.drawingEngine()
        let tool = e.drawingSession.activeDrawingTool
        e.drawingSession.addAnchor(
            DrawingAnchor(period: e.upperPanel.period, candleIndex: 0, price: 50), panel: .upper)
        DrawingEditRouter.commitPendingAndSelect(panel: .upper, mapper: Self.mapper(), engine: e)
        #expect(e.drawingSession.mode == .draw)
        #expect(e.drawingSession.drawingModeActive == true)
        #expect(e.drawingSession.activeDrawingTool == tool)
    }

    // ── N-lock-3（出口 a，对应 M13）：commitPending 返 nil ──

    @Test("N-lock-3 / 出口 a：先有选中 → 多锚 period 不一致致 commitPending 返 nil → 选中被清空、零落库")
    func exitAClearsSelectionAndLandsNothing() {
        let e = Self.drawingEngine()
        #expect(e.appendDrawing(Self.upperCandidate(e, id: "OLD", price: 40)) == true)
        e.drawingSession.setCommittedSelection(id: "OLD", panel: .upper)   // 先建立一个选中
        #expect(e.drawingSession.selectedDrawingID == "OLD")
        let before = e.drawings.count

        // 两个 period 互不相同的锚 → commitPending 的 allSatisfy 门拒 → 返 nil（出口 a）
        e.drawingSession.addAnchor(
            DrawingAnchor(period: e.upperPanel.period, candleIndex: 0, price: 50), panel: .upper)
        e.drawingSession.addAnchor(
            DrawingAnchor(period: e.lowerPanel.period, candleIndex: 1, price: 60), panel: .upper)
        #expect(e.drawingSession.pendingAnchors.count == 2, "两个锚都要在 pending 里，本档才成立")

        DrawingEditRouter.commitPendingAndSelect(panel: .upper, mapper: Self.mapper(), engine: e)

        #expect(e.drawings.count == before, "出口 a 不得落库")
        #expect(e.drawingSession.selectedDrawingID == nil, "出口 a 留下了陈旧选中（M13 要挡的就是这个）")
    }

    // ── N-lock-4（出口 c，对应 M14）：几何预检 nil ──

    @Test("N-lock-4 / 出口 c：先有选中 → 射线锚点越主图右缘致 visibleGeometry 返 nil → 选中被清空、零落库")
    func exitCClearsSelectionAndLandsNothing() {
        let e = Self.drawingEngine()
        #expect(e.appendDrawing(Self.upperCandidate(e, id: "OLD", price: 40)) == true)
        e.drawingSession.setCommittedSelection(id: "OLD", panel: .upper)
        #expect(e.drawingSession.selectedDrawingID == "OLD")
        let before = e.drawings.count

        // 本局默认改成射线；锚落在 candleIndex 20 →
        // indexToX(20) = (20-0)*10 + 0 = 200 ≥ mainChartFrame.maxX(100) → lineXRange 返 nil。
        // ⚠️ 必须**单元级直接造 viewport**：spec §3.2 已证明这一条经真实 tap 恒不可达
        //   （tapToAnchor 的 contains 门 + xToIndex 的 round-trip 后置条件）。
        var s = e.drawingSession.defaultStyle
        s.lineSubType = .ray
        e.drawingSession.setDefaultStyle(s)
        e.drawingSession.addAnchor(
            DrawingAnchor(period: e.upperPanel.period, candleIndex: 20, price: 50), panel: .upper)

        DrawingEditRouter.commitPendingAndSelect(panel: .upper, mapper: Self.mapper(), engine: e)

        #expect(e.drawings.count == before, "出口 c 不得落库（既有落库门，本片一字不改）")
        #expect(e.drawingSession.selectedDrawingID == nil, "出口 c 留下了陈旧选中（= codex spec-R1 那条 high）")
    }

    // ── 边界：② 用的必须是**调用方传进来的** mapper，不是 session 里发布的那一份 ──

    @Test("第 ② 步用调用方传入的 mapper：session 从未发布过视口也照样提交成功（不得顺手改成 fail-closed）")
    func exitCUsesCallerMapperNotSessionMapper() {
        let e = Self.drawingEngine()
        #expect(e.drawingSession.viewportMapper(for: .upper) == nil, "本档要求 session 里没有已发布的视口")
        e.drawingSession.addAnchor(
            DrawingAnchor(period: e.upperPanel.period, candleIndex: 0, price: 50), panel: .upper)

        DrawingEditRouter.commitPendingAndSelect(panel: .upper, mapper: Self.mapper(), engine: e)

        #expect(e.drawings.count == 1,
                "改成 session.viewportMapper(for:) 会在这里变成 fail-closed —— 那是对既有落库门的行为改动")
    }

    // ── A1.5：continuousDrawingEnabled == false 单次画线 ──

    @Test("A1.5：单次画线（水平线 & 多锚趋势线）提交后保持选中并自动切换为 .select，保留会话与激活工具")
    func singleShotCommitSelectsAndTransitionsToSelectMode() throws {
        let e = Self.drawingEngine()
        let m = Self.mapper()
        e.drawingSession.setViewportMapper(m, panel: .upper)
        #expect(DrawingEditRouter.setContinuousDrawingEnabled(false, engine: e) == true)
        #expect(e.drawingSession.continuousDrawingEnabled == false)

        // 1) 单锚水平线提交
        e.drawingSession.addAnchor(
            DrawingAnchor(period: e.upperPanel.period, candleIndex: 2, price: 45), panel: .upper)
        DrawingEditRouter.commitPendingAndSelect(panel: .upper, mapper: m, engine: e)

        let id1 = try #require(e.drawings.last?.id)
        #expect(e.drawingSession.drawingModeActive == true)
        #expect(e.drawingSession.mode == .select)
        #expect(e.drawingSession.selectedDrawingID == id1)
        #expect(e.drawingSession.selectedPanel == .upper)
        #expect(e.drawingSession.activeDrawingTool == .horizontal)

        // 2) 点工具栏重新进入 .draw 画多锚趋势线，提交后同样切入 .select 且保持选中
        DrawingEditRouter.selectOrToggleTool(.trend, engine: e)
        #expect(e.drawingSession.mode == .draw)
        #expect(e.drawingSession.selectedDrawingID == nil)
        e.drawingSession.addAnchor(
            DrawingAnchor(period: e.upperPanel.period, candleIndex: 1, price: 20), panel: .upper)
        e.drawingSession.addAnchor(
            DrawingAnchor(period: e.upperPanel.period, candleIndex: 6, price: 75), panel: .upper)
        DrawingEditRouter.commitPendingAndSelect(panel: .upper, mapper: m, engine: e)

        let id2 = try #require(e.drawings.last?.id)
        #expect(id2 != id1)
        #expect(e.drawingSession.mode == .select)
        #expect(e.drawingSession.selectedDrawingID == id2)
        #expect(e.drawingSession.selectedPanel == .upper)
        #expect(e.drawingSession.activeDrawingTool == .trend)
    }

    @Test("A1.5：单次画线提交后处于 .select —— 改样式仅改选中线不回写默认、锁/删/拖可用、点空白取消选中再点空白不画线、undo 留空选 .select")
    func singleShotPostCommitSelectCoherenceBlankTapUndoAndRearm() throws {
        let e = Self.drawingEngine()
        let m = Self.mapper()
        e.drawingSession.setViewportMapper(m, panel: .upper)
        #expect(DrawingEditRouter.setContinuousDrawingEnabled(false, engine: e) == true)

        let originalDefaultColor = e.drawingSession.defaultStyle.colorToken
        e.drawingSession.addAnchor(
            DrawingAnchor(period: e.upperPanel.period, candleIndex: 2, price: 50), panel: .upper)
        DrawingEditRouter.commitPendingAndSelect(panel: .upper, mapper: m, engine: e)
        let id1 = try #require(e.drawings.last?.id)
        #expect(e.drawingSession.mode == .select)
        #expect(e.drawingSession.selectedDrawingID == id1)

        // 1) 样式面板编辑仅修改选中线，不回写本局默认（D49 .select 语义）
        let targetColor: DrawingColorToken = (originalDefaultColor == .cyan) ? .blue : .cyan
        DrawingEditRouter.applyPanelStyleMutation({ $0.colorToken = targetColor }, engine: e)
        #expect(e.drawings.last?.colorToken == targetColor)
        #expect(e.drawingSession.defaultStyle.colorToken == originalDefaultColor)

        // 2) 锁 / 删 / 拖前置均可用
        #expect(DrawingEditRouter.lockButtonEnabled(engine: e) == true)
        #expect(DrawingEditRouter.deleteButtonEnabled(engine: e) == true)
        #expect(DrawingEditRouter.nodeDragPreconditions(engine: e, panel: .upper, point: CGPoint(x: 20, y: 50)) == true)
        #expect(DrawingEditRouter.toggleLockSelected(engine: e) == true)
        #expect(e.drawings.last?.locked == true)
        #expect(DrawingEditRouter.toggleLockSelected(engine: e) == true)
        #expect(e.drawings.last?.locked == false)

        // 3) 点空白区域取消选中；再点空白区域仍不画新线
        let blankPoint = CGPoint(x: 20, y: m.priceToY(10))
        DrawingEditRouter.handleSelectTap(point: blankPoint, panel: .upper, mapper: m, engine: e)
        #expect(e.drawingSession.selectedDrawingID == nil)
        #expect(e.drawingSession.selectedPanel == nil)
        #expect(e.drawingSession.mode == .select)
        #expect(e.drawings.count == 1)

        DrawingEditRouter.handleSelectTap(point: blankPoint, panel: .upper, mapper: m, engine: e)
        #expect(e.drawings.count == 1)
        #expect(e.drawingSession.selectedDrawingID == nil)

        // 4) 点工具图标重新进 .draw 画第二条，然后 undo 清空选中且停留在 .select（不回退 .draw）
        DrawingEditRouter.selectOrToggleTool(.horizontal, engine: e)
        #expect(e.drawingSession.mode == .draw)
        e.drawingSession.addAnchor(
            DrawingAnchor(period: e.upperPanel.period, candleIndex: 4, price: 30), panel: .upper)
        DrawingEditRouter.commitPendingAndSelect(panel: .upper, mapper: m, engine: e)
        #expect(e.drawings.count == 2)
        let id2 = try #require(e.drawings.last?.id)
        #expect(e.drawingSession.mode == .select)
        #expect(e.drawingSession.selectedDrawingID == id2)

        #expect(DrawingEditRouter.undo(engine: e) == true)
        #expect(e.drawings.count == 1)
        #expect(e.drawingSession.selectedDrawingID == nil)
        #expect(e.drawingSession.selectedPanel == nil)
        #expect(e.drawingSession.mode == .select)
    }

    @Test("A1.5：单次画线下被拒提交（出口 a / 出口 c）清选中并保留 .draw；复盘模式单次提交按 .review 层自动选中并切 .select")
    func singleShotRejectedCommitsAndReviewStayInDraw() {
        let m = Self.mapper()

        // 出口 a：多锚 period 不一致
        let ea = Self.drawingEngine()
        ea.drawingSession.setContinuousDrawingEnabled(false)
        ea.drawingSession.addAnchor(DrawingAnchor(period: ea.upperPanel.period, candleIndex: 0, price: 50), panel: .upper)
        ea.drawingSession.addAnchor(DrawingAnchor(period: ea.lowerPanel.period, candleIndex: 1, price: 60), panel: .upper)
        DrawingEditRouter.commitPendingAndSelect(panel: .upper, mapper: m, engine: ea)
        #expect(ea.drawings.isEmpty)
        #expect(ea.drawingSession.selectedDrawingID == nil)
        #expect(ea.drawingSession.mode == .draw)

        // 出口 c：越主图右缘
        let ec = Self.drawingEngine()
        ec.drawingSession.setContinuousDrawingEnabled(false)
        var s = ec.drawingSession.defaultStyle
        s.lineSubType = .ray
        ec.drawingSession.setDefaultStyle(s)
        ec.drawingSession.addAnchor(DrawingAnchor(period: ec.upperPanel.period, candleIndex: 20, price: 50), panel: .upper)
        DrawingEditRouter.commitPendingAndSelect(panel: .upper, mapper: m, engine: ec)
        #expect(ec.drawings.isEmpty)
        #expect(ec.drawingSession.selectedDrawingID == nil)
        #expect(ec.drawingSession.mode == .draw)

        // 复盘模式：P5 遵循 continuousDrawingEnabled == false 自动以 .review 层选中并切 .select
        let er = Self.drawingEngine(mode: .review)
        er.drawingSession.setContinuousDrawingEnabled(false)
        er.drawingSession.addAnchor(DrawingAnchor(period: er.upperPanel.period, candleIndex: 1, price: 50), panel: .upper)
        DrawingEditRouter.commitPendingAndSelect(panel: .upper, mapper: m, engine: er)
        #expect(er.reviewDrawings.count == 1)
        #expect(er.drawingSession.selectedDrawingID == er.reviewDrawings[0].id)
        #expect(er.drawingSession.selectedLayer == .review)
        #expect(er.drawingSession.mode == .select)
    }

    @Test("A1.5：草稿途中切关保留 pending 并提交后转 .select；.select 态重开保留选中且选工具后恢复连续画线；拖动中/非画线态门控拒改")
    func midDraftAndInSelectToggleBoundariesAndDragGate() throws {
        let e = Self.drawingEngine()
        let m = Self.mapper()
        e.drawingSession.setViewportMapper(m, panel: .upper)

        // 未开会话态拒改
        let inactiveEngine = TrainingEngine.preview()
        #expect(DrawingEditRouter.setContinuousDrawingEnabled(false, engine: inactiveEngine) == false)

        // .draw 多锚草稿途中关闭开关：不丢 pending，不立刻切 .select；提交后才切入 .select
        DrawingEditRouter.selectOrToggleTool(.trend, engine: e)
        e.drawingSession.addAnchor(DrawingAnchor(period: e.upperPanel.period, candleIndex: 1, price: 30), panel: .upper)
        #expect(DrawingEditRouter.setContinuousDrawingEnabled(false, engine: e) == true)
        #expect(e.drawingSession.mode == .draw)
        #expect(e.drawingSession.pendingAnchors.count == 1)

        e.drawingSession.addAnchor(DrawingAnchor(period: e.upperPanel.period, candleIndex: 5, price: 70), panel: .upper)
        DrawingEditRouter.commitPendingAndSelect(panel: .upper, mapper: m, engine: e)
        let firstId = try #require(e.drawings.last?.id)
        #expect(e.drawingSession.mode == .select)
        #expect(e.drawingSession.selectedDrawingID == firstId)

        // 节点拖动中禁止切换 continuousDrawingEnabled
        e.drawingSession.beginNodeDrag(
            .init(panel: .upper, drawingID: firstId, anchorIndex: 0, grabPoint: .zero),
            payload: .single(DrawingAnchor(period: e.upperPanel.period, candleIndex: 1, price: 30))
        )
        #expect(DrawingEditRouter.setContinuousDrawingEnabled(true, engine: e) == false)
        #expect(e.drawingSession.continuousDrawingEnabled == false)
        e.drawingSession.endNodeDrag()

        // .select 态重新打开开关：保留当前选中，选工具进入 .draw 后恢复连续画线
        #expect(DrawingEditRouter.setContinuousDrawingEnabled(true, engine: e) == true)
        #expect(e.drawingSession.mode == .select)
        #expect(e.drawingSession.selectedDrawingID == firstId)

        DrawingEditRouter.selectOrToggleTool(.horizontal, engine: e)
        e.drawingSession.addAnchor(DrawingAnchor(period: e.upperPanel.period, candleIndex: 2, price: 40), panel: .upper)
        DrawingEditRouter.commitPendingAndSelect(panel: .upper, mapper: m, engine: e)
        #expect(e.drawingSession.mode == .draw)
    }
}
