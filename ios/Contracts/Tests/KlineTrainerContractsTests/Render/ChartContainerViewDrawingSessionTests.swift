// ios/Contracts/Tests/KlineTrainerContractsTests/Render/ChartContainerViewDrawingSessionTests.swift
// Spec: 2026-07-10-drawing-tools-P1b-split-addendum.md §3.3（#1 #2 #3 #5）
// **必须跨两个真实 Coordinator**（codex R31-high）：只在同一个 manager 上调两次，测不出
// 「私有 pending 跨 Coordinator 不可见」这个真缺陷。
// 平台门：UIKit-only（Catalyst / 模拟器跑；macOS host swift test 整份不编译）。
#if canImport(UIKit)
import Testing
import SwiftUI
import UIKit
import CoreGraphics
@testable import KlineTrainerContracts

@Suite("ChartContainerView × DrawingSession：全局会话 / 双面板 / 连续画线")
@MainActor
struct ChartContainerViewDrawingSessionTests {

    private let bounds = CGRect(x: 0, y: 0, width: 320, height: 480)

    /// 造「一个 engine + 上下两个真 Coordinator（各自真 KLineView，已布局出有效 viewport）」。
    private func makeRig() -> (TrainingEngine, ChartContainerView.Coordinator, ChartContainerView.Coordinator,
                               KLineView, KLineView) {
        let engine = TrainingEngine.preview()
        let upperC = ChartContainerView(panel: .upper, engine: engine).makeCoordinator()
        let lowerC = ChartContainerView(panel: .lower, engine: engine).makeCoordinator()
        let upperV = KLineView(frame: bounds)
        let lowerV = KLineView(frame: bounds)
        upperC.attach(to: upperV)
        lowerC.attach(to: lowerV)
        upperC.rebuildRenderState(bounds: bounds)   // 出真 viewport（candleStep > 0）
        lowerC.rebuildRenderState(bounds: bounds)
        return (engine, upperC, lowerC, upperV, lowerV)
    }

    /// 主图区内一个**真实可见 candle 上**的可落锚点 = 首根可见 candle 的中心。
    /// ⚠️ 不可用 `mainChartFrame.midX`：preview rig 的可见 slice 只有 1 根（panel 周期是 m60/daily，
    /// 各 2/1 根，且 reveal 钳 sliceEnd 到 currentIdx+1=1；candleStep=320/80=4pt）→ midX=160 落在
    /// 右侧 overscroll 空白区，xToIndex=40 越界，被 R7 fail-closed 校验拒掉（这本就是坏数据路径）。
    private func mainChartPoint(_ view: KLineView) -> CGPoint {
        let vp = view.renderState.viewport
        let mapper = CoordinateMapper(viewport: vp, displayScale: view.traitCollection.displayScale)
        return CGPoint(x: mapper.indexToX(vp.startIndex),
                       y: vp.mainChartFrame.midY)
    }

    @Test("#2 D42：上面板画一条、下面板画一条 —— 两条都提交，period 各自绑所在面板当时的周期")
    func bothPanelsCanDraw() {
        let (engine, upperC, lowerC, upperV, lowerV) = makeRig()
        engine.toggleDrawingMode()

        upperC.handleDrawingTapForTesting(at: mainChartPoint(upperV))
        lowerC.handleDrawingTapForTesting(at: mainChartPoint(lowerV))

        #expect(engine.drawings.count == 2)                       // ← 改造前：下面板那一下没反应
        #expect(engine.drawings[0].period == engine.upperPanel.period)   // D29 周期绑定
        #expect(engine.drawings[1].period == engine.lowerPanel.period)
        #expect(engine.drawings[0].panelPosition == 0)
        #expect(engine.drawings[1].panelPosition == 1)
    }

    @Test("#5 连续画线：同一面板连点三次 → 三条线；每次提交后会话与工具仍在")
    func continuousDrawing() {
        let (engine, upperC, _, upperV, _) = makeRig()
        engine.toggleDrawingMode()
        let p = mainChartPoint(upperV)

        upperC.handleDrawingTapForTesting(at: p)
        #expect(engine.drawingSession.drawingModeActive == true)   // ← 改造前：画完一条就退出了
        #expect(engine.drawingSession.activeDrawingTool == .horizontal)
        upperC.handleDrawingTapForTesting(at: p)
        upperC.handleDrawingTapForTesting(at: p)

        #expect(engine.drawings.count == 3)
        #expect(engine.drawingSession.drawingModeActive == true)
        #expect(engine.drawingSession.activeDrawingTool == .horizontal)
        #expect(engine.drawingSession.pendingAnchors.isEmpty)      // 提交后 pending 清空
    }

    @Test("#3 D31 跨 Coordinator：上面板 pending + 下面板落锚 → 只丢 pending，工具/会话存活")
    func crossCoordinatorPendingDiscard() {
        let (engine, upperC, lowerC, upperV, lowerV) = makeRig()
        // 2 锚工具场景：.trend 需要 2 锚 → 落 1 锚不会提交，pending 留得住。
        engine.drawingSession.activate(tool: .trend)
        engine.armPanelForDrawing(.trend, panel: .upper)
        engine.armPanelForDrawing(.trend, panel: .lower)
        upperC.handleDrawingTapForTesting(at: mainChartPoint(upperV))
        #expect(engine.drawingSession.pendingAnchors.count == 1)
        #expect(engine.drawingSession.pendingAnchorPanel == .upper)

        lowerC.handleDrawingTapForTesting(at: mainChartPoint(lowerV))   // 打到**另一个** Coordinator

        #expect(engine.drawingSession.pendingAnchors.count == 1)        // 上面板那个被丢，只剩下面板的新锚
        #expect(engine.drawingSession.pendingAnchorPanel == .lower)     // ← 私有 pending 时下面板清不掉上面板的
        #expect(engine.drawingSession.activeDrawingTool == .trend)   // ← 走 discardPendingAnchors，不是 cancel()
        #expect(engine.drawingSession.drawingModeActive == true)
        #expect(engine.drawings.isEmpty)                                 // 未成形，不提交
    }

    @Test("#1 D39：反复 sync/updateUIView **不改写**工具（1b-i 的类型行 toggle 不会被撤销）")
    func repeatedSyncNeverRewritesTool() {
        let (engine, upperC, _, upperV, _) = makeRig()
        // 模拟「选了另一工具」(.ray)：证明 sync 不会把它 re-arm 回 .horizontal。
        engine.drawingSession.activate(tool: .ray)
        engine.armPanelForDrawing(.ray, panel: .upper)
        engine.armPanelForDrawing(.ray, panel: .lower)
        for _ in 0..<5 {
            upperC.sync(panel: .upper, engine: engine, view: upperV)   // = updateUIView 反复触发
        }
        #expect(engine.drawingSession.activeDrawingTool == .ray)  // ← 改造前会被 re-arm 成 .horizontal
        #expect(engine.drawingSession.drawingModeActive == true)
    }

    @Test("#1 D39：未开会话时 sync **不会**自动武装任何工具（re-arm 已删除）")
    func syncNeverArmsToolWhenSessionOff() {
        let (engine, upperC, _, upperV, _) = makeRig()
        for _ in 0..<5 {
            upperC.sync(panel: .upper, engine: engine, view: upperV)
        }
        #expect(engine.drawingSession.drawingModeActive == false)
        #expect(engine.drawingSession.activeDrawingTool == nil)
    }

    @Test("codex R7 fail-closed：主图内 overscroll 空白区的 tap（越界 candleIndex）→ 不落锚不落库，会话存活")
    func outOfRangeTapIsDiscardedFailClosed() {
        let (engine, upperC, _, upperV, _) = makeRig()
        engine.toggleDrawingMode()
        // preview rig 实证：可见 slice 只有 index 0 一根；midX=160 在主图内但 xToIndex=40（不存在的 candle）
        let f = upperV.renderState.viewport.mainChartFrame
        upperC.handleDrawingTapForTesting(at: CGPoint(x: f.midX, y: f.midY))
        #expect(engine.drawings.isEmpty)                                 // 越界 tap 不落库（改造前会存 candleIndex=40 坏数据）
        #expect(engine.drawingSession.pendingAnchors.isEmpty)            // 也不留 pending
        #expect(engine.drawingSession.drawingModeActive == true)         // fail-closed 只丢这次 tap，不砸会话
        #expect(engine.drawingSession.activeDrawingTool == .horizontal)
        // 随后点真实可见 candle 仍能画（校验不误伤正常路径）
        upperC.handleDrawingTapForTesting(at: mainChartPoint(upperV))
        #expect(engine.drawings.count == 1)
    }

    @Test("未开会话时点图 = 不画线")
    func tapDoesNothingWhenSessionOff() {
        let (engine, upperC, _, upperV, _) = makeRig()
        upperC.handleDrawingTapForTesting(at: mainChartPoint(upperV))
        #expect(engine.drawings.isEmpty)
    }

    @Test("1a-iv：惯性未停时点击 —— 锚落在**定住后**视口映射的那根 K 线上，且提交后图不再滑")
    func tapDuringInertiaUsesSettledViewport() {
        // 需要「真滚得动 + 可控帧驱动」的 engine：makeRig 的 preview fixture 只有 1 根可见 candle、滚不动。
        let (engine, fakes) = TrainingEnginePanLinkageTests.makeEngine(count: 200, tick: 150)
        let panelBounds = TrainingEnginePanLinkageTests.bounds       // 800×600，makeEngine 已 recordRenderBounds
        let c = ChartContainerView(panel: .upper, engine: engine).makeCoordinator()
        let v = KLineView(frame: panelBounds)
        c.attach(to: v)
        c.rebuildRenderState(bounds: panelBounds)
        engine.toggleDrawingMode()
        #expect(engine.isDrawingActive(on: .upper))                  // 前置：真在画线态

        // 甩出惯性 → 记下「滑动中」这一帧的 renderState → 再让 engine 多跑 6 帧但**不重建** → view 里的 viewport 变 stale
        engine.beginPan(panel: .upper)
        engine.applyPanOffset(deltaPixels: 200, renderBounds: panelBounds, panel: .upper)
        engine.endPan(velocity: 3000, renderBounds: panelBounds, panel: .upper)
        c.rebuildRenderState(bounds: panelBounds)
        let staleVP = v.renderState.viewport
        for _ in 0..<6 { _ = fakes().last?.fire(1.0 / 60.0) }

        // 取可见 slice **中部**的点：定住后索引会平移几根，取首根会掉出 slice 被 tapToAnchor fail-closed 拒掉。
        let staleMapper = CoordinateMapper(viewport: staleVP, displayScale: v.traitCollection.displayScale)
        let midIdx = staleVP.startIndex + staleVP.visibleCount / 2
        let point = CGPoint(x: staleMapper.indexToX(midIdx),
                            y: staleVP.mainChartFrame.midY)

        c.handleDrawingTapForTesting(at: point)

        let settledMapper = CoordinateMapper(viewport: v.renderState.viewport,
                                             displayScale: v.traitCollection.displayScale)
        let settledIdx = settledMapper.nearestIndex(forX: point.x)
        #expect(settledIdx != staleMapper.nearestIndex(forX: point.x))         // 防假绿：stale 与 settled 真的映射到不同 candle
        #expect(engine.drawings.count == 1)                          // 线真的落了（没被 fail-closed 守卫吞掉）
        #expect(engine.drawings.first?.anchors.first?.candleIndex == settledIdx)   // ⭐用的是定住后的映射

        let afterTap = engine.upperPanel.offset
        for _ in 0..<10 { _ = fakes().last?.fire(1.0 / 60.0) }
        #expect(engine.upperPanel.offset == afterTap)                // ⭐惯性已被 tap 截住，提交后图不再滑
    }

    // MARK: - 1b-i PR-3：选择态 tap 接线（D34 复盘门 / D37 未命中清空 / D53 盾优先 / D54 画线态不 hitTest）

    /// 复盘 rig：与 `makeRig()` 同构，但 engine 是 review flow。
    /// engine 复用既有 `TrainingEngineDrawingCommitTests.reviewEngine()`（`:76-90`，两面板均 `.m3`）。
    private func makeReviewRig() -> (TrainingEngine, ChartContainerView.Coordinator, KLineView) {
        let engine = TrainingEngineDrawingCommitTests.reviewEngine()
        let c = ChartContainerView(panel: .upper, engine: engine).makeCoordinator()
        let v = KLineView(frame: bounds)
        c.attach(to: v)
        c.rebuildRenderState(bounds: bounds)     // 出真 viewport（candleStep > 0）
        return (engine, c, v)
    }

    @Test("D34 反向对照（防过度 fail-closed）：复盘的**画线态** tap 照常落线 —— 复盘画线是既有功能，不得回归")
    func reviewModeStillDrawsInDrawMode() {
        let (engine, c, v) = makeReviewRig()
        engine.toggleDrawingMode()
        #expect(engine.drawingSession.drawingModeActive == true)   // 前提成立
        #expect(engine.drawingSession.mode == .draw)               // 前提：默认就是画线态

        c.handleDrawingTapForTesting(at: mainChartPoint(v))

        #expect(engine.reviewDrawings.count == 1, "复盘画线是 1a-iii 起的既有功能，本切片不得回归")
        #expect(engine.drawings.isEmpty, "复盘新画线不得污染原训练线")
    }

    @Test("P5 D213：复盘**选择态**按双层命中（.review 可选中并捕获拖动；.original 只读禁拖且不得写入原训练线）")
    func reviewModeNeverSelects() {
        let (engine, c, v) = makeReviewRig()
        let m = CoordinateMapper(viewport: v.renderState.viewport, displayScale: v.traitCollection.displayScale)
        let p = mainChartPoint(v)
        let origYPrice = m.yToPrice(p.y + 30)
        let orig = DrawingObject(
            id: "ORIG_H",
            toolType: .horizontal,
            anchors: [DrawingAnchor(period: engine.upperPanel.period, candleIndex: 2, price: origYPrice)],
            isExtended: false,
            panelPosition: 0,
            revealTick: 0,
            period: engine.upperPanel.period
        )
        engine.injectDrawingsForTesting([orig])

        engine.toggleDrawingMode()
        c.handleDrawingTapForTesting(at: p)                        // 画线态落一条复盘线
        #expect(engine.reviewDrawings.count == 1)
        let reviewID = engine.reviewDrawings[0].id
        engine.drawingSession.setMode(.select)
        #expect(engine.drawingSession.mode == .select)

        // 点中 .review 线 → 授予 .review 层选中，且允许拖动候选
        c.handleDrawingTapForTesting(at: p)
        #expect(engine.drawingSession.selectedDrawingID == reviewID)
        #expect(engine.drawingSession.selectedPanel == .upper)
        #expect(engine.drawingSession.selectedLayer == .review)
        c.captureNodeDragCandidateForTesting(at: p)
        #expect(c.nodeDragCandidateForTesting?.drawingID == reviewID)

        // 点中 .original 线 → 授予 .original 只读选中，但阻断节点拖动候选且不碰原训练线
        let pOrig = CGPoint(x: p.x, y: m.priceToY(origYPrice))
        c.handleDrawingTapForTesting(at: pOrig)
        #expect(engine.drawingSession.selectedDrawingID == "ORIG_H")
        #expect(engine.drawingSession.selectedPanel == .upper)
        #expect(engine.drawingSession.selectedLayer == .original)
        c.captureNodeDragCandidateForTesting(at: pOrig)
        #expect(c.nodeDragCandidateForTesting == nil)
        #expect(engine.drawings.count == 1)
        #expect(engine.reviewDrawings.count == 1)
    }

    @Test("D37：选择态未命中 → 清空选中、且不落锚（先命中建立选中，再点空白处）")
    func selectModeMissClearsSelectionAndDrawsNothing() throws {
        let (engine, upperC, _, upperV, _) = makeRig()
        engine.toggleDrawingMode()
        let onLine = mainChartPoint(upperV)
        upperC.handleDrawingTapForTesting(at: onLine)              // 画线态落一条
        try #require(engine.drawings.count == 1)                   // 前提成立
        engine.drawingSession.setMode(.select)
        upperC.handleDrawingTapForTesting(at: onLine)              // 选择态命中它
        let hitID = engine.drawings[0].id
        #expect(engine.drawingSession.selectedDrawingID == hitID)  // 前提成立（否则"被清空"恒真）
        #expect(engine.drawingSession.selectedPanel == .upper)

        // 同一列、纵向挪开 60pt（远超 8pt 命中容差），仍落在主图内
        let frame = upperV.renderState.viewport.mainChartFrame
        let missY = onLine.y - 60 >= frame.minY ? onLine.y - 60 : onLine.y + 60
        #expect(abs(missY - onLine.y) > 8)                         // 自证：这确实是个"未命中"的点
        #expect(missY >= frame.minY && missY <= frame.maxY)        // 自证：仍在主图内（不是靠出界侥幸未命中）
        // ⭐ 命中那一刻，**渲染态**也必须立刻带上它（只断言 session 状态证明不了用户看得见高亮）
        #expect(upperV.renderState.selectedDrawingID == hitID,
                "命中后必须立刻重建渲染态，否则本帧画的还是旧选中（D41/D55）")

        upperC.handleDrawingTapForTesting(at: CGPoint(x: onLine.x, y: missY))

        #expect(engine.drawingSession.selectedDrawingID == nil, "未命中必须清空选中（D37）")
        #expect(engine.drawingSession.selectedPanel == nil)
        #expect(engine.drawings.count == 1, "选择态未命中也绝不落锚")
        #expect(upperV.renderState.selectedDrawingID == nil, "清空后渲染态也必须立刻不再高亮")
    }


    @Test("D41/D108 端到端：tap 命中 → 线仍是自己的颜色 + 画出节点（像素级，不只是状态位）")
    func selectedLineActuallyRendersHighlighted() throws {
        let (engine, upperC, _, upperV, _) = makeRig()
        engine.toggleDrawingMode()
        let p = mainChartPoint(upperV)
        upperC.handleDrawingTapForTesting(at: p)                   // 画线态落一条
        try #require(engine.drawings.count == 1)                   // 前提成立
        engine.drawingSession.setMode(.select)
        // D85 起 `.draw` 提交会自动选中刚画的那条（spec D54：推翻「画线态选中恒为空」这一句，
        // 四条清空 clause 全留）；但态切换本身仍会清空选中（D54 clause 2 原样保留）——
        // `setMode(.select)` 之后选中已是 nil。渲染态是直连 Coordinator，不经 updateUIView，
        // 必须手动重建才能让 `upperV.renderState` 反映这次清空（否则下面 `before` 会带着旧高亮）。
        upperC.rebuildRenderState(bounds: bounds)
        #expect(upperV.renderState.drawings.count == 1)             // 前提成立：线真的进渲染态了
        #expect(upperV.renderState.selectedDrawingID == nil,
                "态切换后必须已清空选中，否则下面 before 起点不干净，后面的差异断言就恒真")

        // 选中前：画出来的是它自己的 colorToken 色
        let before = Self.litPixels(of: upperV)
        #expect(!before.isEmpty, "对照组必须真的画出了线（否则下面的差异断言恒真）")

        // P1c 第 2 片 Task 5：只看**锚点投影的那一个点**，不看整张图 ——
        // 整图会把轴标签（暗色 0.92）与 MACD DIF（纯白 1.0）误判成节点（codex plan-R2）。
        // renderState.viewport 就是这一帧真正渲染用过的视口（PR-4 已钉死它与实际渲染逐字相等）。
        let mp = CoordinateMapper(viewport: upperV.renderState.viewport, displayScale: upperV.traitCollection.displayScale)
        let anchor0 = engine.drawings[0].anchors[0]
        let ax = Int(mp.indexToX(anchor0.candleIndex)), ay = Int(mp.priceToY(anchor0.price))
        let beforeAtAnchor = Self.pixelAt(upperV, x: ax, y: ay)

        upperC.handleDrawingTapForTesting(at: p)                   // 选择态命中
        #expect(engine.drawingSession.selectedDrawingID == engine.drawings[0].id)   // 前提成立

        let after = Self.litPixels(of: upperV)
        #expect(!after.isEmpty, "选中后线仍要画出来（不能因为高亮反而消失）")
// D108：线**不再变色** —— 选中前后都必须能找到它自己的 colorToken 色（本例出厂橙）。
        let expOrange = DrawingColorResolver.resolve(.orange, scheme: .light)
        let expOrangeDark = DrawingColorResolver.resolve(.orange, scheme: .dark)
        #expect(after.contains { px in
            [expOrange, expOrangeDark].contains { e in
                abs(px.r - CGFloat(e.red)) < 0.06 && abs(px.g - CGFloat(e.green)) < 0.06
                && abs(px.b - CGFloat(e.blue)) < 0.06 }
        }, "选中后线必须仍是它自己的颜色（D108 取消变蓝）")
        #expect(before != after, "选中前后画面必须真的不同，否则高亮等于没做")

        // P1c 第 2 片 Task 5：受控点对比 —— 靠「橙 → ink」的转变，不靠绝对亮度
        let afterAtAnchor = Self.pixelAt(upperV, x: ax, y: ay)
        // 出厂橙昼夜同值（`DrawingColorResolver.swift:10` 逐字：legacy 默认，昼夜同）⇒ 只需一套
        let orange = DrawingColorResolver.resolve(.orange, scheme: .light)
        func isOrange(_ px: Px?) -> Bool {
            guard let px else { return false }
            return abs(px.r - CGFloat(orange.red)) < 0.06 && abs(px.g - CGFloat(orange.green)) < 0.06
                && abs(px.b - CGFloat(orange.blue)) < 0.06
        }
        // ink 判据收紧到 0.06 / 0.94：⛔ 不能用 0.12 —— 暗色背景蓝通道正好是 0.12，会擦边翻转
        func isInk(_ px: Px?) -> Bool {
            guard let px else { return false }
            return (px.r < 0.06 && px.g < 0.06 && px.b < 0.06)
                || (px.r > 0.94 && px.g > 0.94 && px.b > 0.94)
        }
        #expect(isOrange(beforeAtAnchor),
                "前提：未选中时锚点处画的是线自己的橙色（否则下面「变成 ink」的断言无从谈起）")
        #expect(isInk(afterAtAnchor), "选中后锚点处必须被节点覆盖成 ink（纯黑或纯白）")
        #expect(!isOrange(afterAtAnchor), "选中后该点不得还是橙色 —— 那说明节点没画上去")
    }

    @Test("D40 路由（行为级）：最上层但**未揭示**的线不得被选中 —— 证明命中吃的是 visibleDrawings 不是 engine.drawings")
    func hitIgnoresUnrevealedTopmostLine() throws {
        let (engine, upperC, _, upperV, _) = makeRig()
        engine.toggleDrawingMode()
        let p = mainChartPoint(upperV)
        upperC.handleDrawingTapForTesting(at: p)                   // 画线态落一条（revealTick = 当时 tick）
        try #require(engine.drawings.count == 1)                   // 前提成立
        let visible = engine.drawings[0]
        // 在它**之上**（数组末尾 = z-order 最上层）注入一条同几何、但 revealTick 远在未来的线。
        // 命中若直接吃 `engine.drawings`（绕过渐显过滤），逆序第一个命中的就是这条幽灵线。
        let ghost = DrawingObject(id: "UNREVEALED", toolType: visible.toolType, anchors: visible.anchors,
                                  isExtended: visible.isExtended, panelPosition: visible.panelPosition,
                                  revealTick: engine.tick.globalTickIndex + 9_999, period: visible.period)
        engine.injectDrawingsForTesting([visible, ghost])
        engine.drawingSession.setMode(.select)

        upperC.handleDrawingTapForTesting(at: p)

        #expect(engine.drawingSession.selectedDrawingID == visible.id,
                "未揭示的线不在渲染集合里 → 也不该在命中集合里（D40）")
    }

    @Test("D40 路由（行为级）：属于**另一个面板**的线不得在本面板被选中（belongsToPanel 过滤真的生效）")
    func hitIgnoresOtherPanelLine() throws {
        let (engine, upperC, _, upperV, _) = makeRig()
        engine.toggleDrawingMode()
        let p = mainChartPoint(upperV)
        upperC.handleDrawingTapForTesting(at: p)
        try #require(engine.drawings.count == 1)                   // 前提成立
        let mine = engine.drawings[0]
        #expect(mine.period == engine.upperPanel.period)           // 前提：它确实属于上面板
        #expect(engine.upperPanel.period != engine.lowerPanel.period)   // 前提：两面板周期不同（非 fail-safe 态）
        // 同几何、同 revealTick，但 period 绑到**下**面板 → belongsToPanel 判它不属于上面板
        let other = DrawingObject(id: "OTHER_PANEL", toolType: mine.toolType,
                                  anchors: [DrawingAnchor(period: engine.lowerPanel.period,
                                                          candleIndex: mine.anchors[0].candleIndex,
                                                          price: mine.anchors[0].price)],
                                  isExtended: mine.isExtended, panelPosition: 1,
                                  revealTick: mine.revealTick, period: engine.lowerPanel.period)
        engine.injectDrawingsForTesting([mine, other])
        engine.drawingSession.setMode(.select)

        upperC.handleDrawingTapForTesting(at: p)

        #expect(engine.drawingSession.selectedDrawingID == mine.id,
                "另一个面板的线不在本面板渲染集合里 → 也不该在本面板命中集合里（D40/D29）")
        #expect(engine.drawingSession.selectedPanel == .upper)
    }

    @Test("D41 跨面板：在另一个面板选中后，原面板刷新时高亮必须消失（不得两条同时高亮）")
    func selectingInOtherPanelUnhighlightsSibling() {
        let (engine, upperC, lowerC, upperV, lowerV) = makeRig()
        engine.toggleDrawingMode()
        let pUp = mainChartPoint(upperV), pLow = mainChartPoint(lowerV)
        upperC.handleDrawingTapForTesting(at: pUp)                 // 上面板一条
        lowerC.handleDrawingTapForTesting(at: pLow)                // 下面板一条
        #expect(engine.drawings.count == 2)                        // 前提成立
        engine.drawingSession.setMode(.select)

        lowerC.handleDrawingTapForTesting(at: pLow)                // 先选中下面板那条
        let lowID = engine.drawingSession.selectedDrawingID
        #expect(lowID != nil)                                      // 前提成立
        #expect(lowerV.renderState.selectedDrawingID == lowID)     // 下面板确实高亮着
        upperC.rebuildRenderState(bounds: bounds)
        #expect(upperV.renderState.selectedDrawingID == nil, "上面板不该被下面板的选中点亮（二元组门）")

        upperC.handleDrawingTapForTesting(at: pUp)                 // 改选上面板那条
        #expect(engine.drawingSession.selectedPanel == .upper)
        #expect(upperV.renderState.selectedDrawingID == engine.drawingSession.selectedDrawingID)

        // ⚠️ 本 rig 是直连 Coordinator、不经 `updateUIView` → sibling 不会自动刷新，必须手动触发一次
        //    （生产靠 observation：`rebuildRenderState` 在 bounds 守卫**之前**显式读了选中二元组，
        //     Task 3 Step 5 已建立该订阅，并由 `rebuildRenderStateSubscribesToPanelState` 源码守卫钉死；
        //     observation 的真实触发**单测测不到**，同本仓「图表冻结」那次回归的处置）。
        lowerC.rebuildRenderState(bounds: bounds)
        #expect(lowerV.renderState.selectedDrawingID == nil,
                "下面板刷新后必须不再高亮 —— 否则屏幕上会同时有两条选中线")
    }

    /// ⚠️ **必须是具名 `Equatable` 结构体，不能用元组**（codex plan-R6-F1）：Swift 的元组**不遵循协议**，
    /// 故 `[(r: CGFloat, g: CGFloat, b: CGFloat)]` 不是 `Equatable` 的 `Array`，`before != after`
    /// **类型检查就过不了**。而这段是 UIKit-gated 的 → host `swift test` 整份不编译、发现不了，
    /// 要等到 Catalyst 闸门才炸。（既有的 `HorizontalLineToolTests.litColumn` 返回元组数组是安全的，
    /// 因为那边只 `contains {…}` 逐元素比，从不比整个数组。）
    private struct Px: Equatable { let r: CGFloat; let g: CGFloat; let b: CGFloat }

    /// 取 `view` 当前渲染后、某个**精确像素**的颜色（反 premultiplied）。
    /// 与 `litPixels(of:)` 同一条渲染链（renderState → drawDrawings → …），
    /// 区别只在于**保留坐标**，因而不会把别处的轴标签 / 指标线误当成节点。
    @MainActor
    private static func pixelAt(_ view: KLineView, x: Int, y: Int) -> Px? {
        let w = Int(view.bounds.width), h = Int(view.bounds.height)
        guard x >= 0, x < w, y >= 0, y < h else { return nil }
        var data = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &data, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        UIGraphicsPushContext(ctx)
        view.draw(view.bounds)
        UIGraphicsPopContext()
        // ⛔ 行序是 bottom-up（已实测）：内存行 = h - 1 - CG的y
        let i = ((h - 1 - y) * w + x) * 4
        let a = CGFloat(data[i+3]) / 255
        guard a > 0.3 else { return nil }
        return Px(r: CGFloat(data[i])/255/a, g: CGFloat(data[i+1])/255/a, b: CGFloat(data[i+2])/255/a)
    }

    /// 把 `view` 当前 renderState 画进一张 bitmap，返回线像素的（反 premultiplied）颜色。
    /// 与 `HorizontalLineToolTests.litColumn` 同思路，但走的是**真实 `KLineView.draw(_:)` 派发链**
    /// （renderState → drawDrawings → tool.render），这才证明得了「选中态一路流到了像素」。
    private static func litPixels(of view: KLineView) -> [Px] {
        let w = Int(view.bounds.width), h = Int(view.bounds.height)
        var data = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &data, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        UIGraphicsPushContext(ctx)
        view.draw(view.bounds)
        UIGraphicsPopContext()
        var out: [Px] = []
        for i in stride(from: 0, to: w * h * 4, by: 4) {
            let a = CGFloat(data[i + 3]) / 255
            guard a > 0.3 else { continue }
            out.append(Px(r: CGFloat(data[i]) / 255 / a,
                          g: CGFloat(data[i + 1]) / 255 / a,
                          b: CGFloat(data[i + 2]) / 255 / a))
        }
        return out
    }

    @Test("D54：画线态单击**恒落锚**、绝不 hitTest —— 点在已有线上是又叠一条，不是选中它（验收 #5）")
    func drawModeTapAlwaysAnchorsNeverSelects() throws {
        let (engine, upperC, _, upperV, _) = makeRig()
        engine.toggleDrawingMode()
        let p = mainChartPoint(upperV)
        upperC.handleDrawingTapForTesting(at: p)
        #expect(engine.drawings.count == 1)                        // 前提成立
        #expect(engine.drawingSession.mode == .draw)
        let firstId = try #require(engine.drawings.last?.id)

        upperC.handleDrawingTapForTesting(at: p)                   // 同一点再来一下

        #expect(engine.drawings.count == 2, "画线态点在已有线上 = 又叠一条重合线，不是选中")
        // D85 起画线态提交会自动选中**刚画的那条**（spec D54：推翻「画线态选中恒为空」这一句，
        // 四条清空 clause 全留）。本测试钉的是**结果态**：提交后选中的必须是刚画的那条新线
        // （secondId），不能停在旧的（firstId）或变成 nil。
        // ⚠️ 本断言**不能**区分「真自动选中」与「提交后又跑了一次 hitTest」——两者结果恰好重合：
        //    `DrawingHitTester.firstHit` 是 `ordered.reversed().first`（取最上层，
        //    `Drawing/DrawingHitTester.swift:22`），两条重合线里第二条最后 append、z-order 最上层，
        //    坏实现选到的也会是 secondId。
        // 「画线态恒不做命中判定」这条**机制**不靠本测试证明，由三条结构守卫分别承担：
        //   ① `DrawingHitTester.firstHit(` 在 Sources/ 里恰好 1 个调用点，钉死在 `.select` 分支
        //      （`ChartContainerView.swift:380`）—— `DrawingHitTesterTests.hitDispatchIsSinglePoint`；
        //   ② `setSelection(id:` 在 Sources/ 里恰好 1 个调用点，同样钉在 `.select` 分支
        //      （`ChartContainerView.swift:382`）—— G5
        //      （`DrawingAutoSelectSourceGuardTests.testG5_setSelectionHasExactlyOneCallSiteInChartContainerView`）；
        //   ③ 即便有人硬调 `setSelection`，它自己的守卫是 `mode == .select` fail-closed（D82，
        //      `DrawingSession.swift:98`），画线态下恒为空操作 —— `N-lock-1`（`DrawingSessionTests.swift:488`）。
        let secondId = try #require(engine.drawings.last?.id)
        #expect(secondId != firstId)
        #expect(engine.drawingSession.selectedDrawingID == secondId,
                "画线态提交后必须选中刚画的这条新线（结果态；「不是 hitTest 命中已有线」这条机制由上方三条结构守卫另行承担）")
    }

    @Test("N6/D53：`.pending` 盾对**选择态**同样拒收 —— 既不选中也不落锚")
    func pendingShieldRejectsSelectTap() {
        let (engine, upperC, _, upperV, _) = makeRig()
        engine.toggleDrawingMode()
        let p = mainChartPoint(upperV)
        upperC.handleDrawingTapForTesting(at: p)                   // 无盾时先落一条（保证 p 上有线）
        #expect(engine.drawings.count == 1)                        // 前提成立
        engine.drawingSession.setMode(.select)
        engine.drawingSession.setStylePanelVisible(true)           // 两面板 → .pending（fail-closed 窗口）
        #expect(engine.drawingSession.shield[0] == .pending)       // 前提成立

        upperC.handleDrawingTapForTesting(at: p)

        #expect(engine.drawingSession.selectedDrawingID == nil, ".pending 拒收一切 tap，选择态不例外（D53）")
        #expect(engine.drawings.count == 1)
    }

    @Test("N6/D53：`.rect` 区内的选择态 tap 被挡、区外正常选中（证明分叉在盾之后、且盾不过度屏蔽）")
    func rectShieldBlocksSelectInsideOnly() throws {
        let (engine, upperC, _, upperV, _) = makeRig()
        engine.toggleDrawingMode()
        let p = mainChartPoint(upperV)
        upperC.handleDrawingTapForTesting(at: p)
        try #require(engine.drawings.count == 1)                   // 前提成立
        let hitID = engine.drawings[0].id
        engine.drawingSession.setMode(.select)

        // ① 盾盖住 p → 拒收
        let covering = CGRect(x: p.x - 20, y: p.y - 20, width: 40, height: 40)
        #expect(covering.contains(p))                              // 自证：这个盾确实盖住了 p
        engine.drawingSession.setShield(.rect(covering), panel: .upper)
        upperC.handleDrawingTapForTesting(at: p)
        #expect(engine.drawingSession.selectedDrawingID == nil, "盾内的 tap 既不落锚也不选中")

        // ② 盾挪到别处（区外）→ 同一点正常选中。**没有这一半**，实现完全可以用「有盾就一律拒收」骗过 ①
        let far = CGRect(x: 0, y: 0, width: 8, height: 8)
        #expect(!far.contains(p))                                  // 自证：这个盾没盖住 p
        engine.drawingSession.setShield(.rect(far), panel: .upper)
        upperC.handleDrawingTapForTesting(at: p)
        #expect(engine.drawingSession.selectedDrawingID == hitID, "盾外的 tap 应正常命中选中")
        #expect(engine.drawings.count == 1, "选择态命中不落锚")
    }

    // MARK: - PR-4：Coordinator 发布视口 mapper + 延后刷新几何提示（PD1/PD2）

    @Test("PR-4：rebuildRenderState 发布的是**这一帧渲染真用过**的视口（与 view.renderState.viewport 逐字相等）")
    func coordinatorPublishesRenderedViewport() {
        let (engine, upperC, lowerC, upperV, lowerV) = makeRig()
        let published = try! #require(engine.drawingSession.viewportMapper(for: .upper))
        #expect(published.viewport == upperV.renderState.viewport,
                "发布的视口与真实渲染态不一致 —— 几何门会与屏幕上看到的分叉")
        #expect(published.displayScale == upperV.traitCollection.displayScale)
        // 两个面板各自发布、互不覆盖
        let lower = try! #require(engine.drawingSession.viewportMapper(for: .lower))
        #expect(lower.viewport == lowerV.renderState.viewport)
        _ = (upperC, lowerC)
    }

    @Test("PR-4（codex plan-R1-F2 专项）：几何提示由 **Coordinator 真实路径**刷新 —— 选中一条价位远在视口外的线 → 提示转 false")
    func coordinatorRefreshesGeometryHint() async throws {
        let (engine, upperC, _, upperV, _) = makeRig()
        engine.toggleDrawingMode()
        upperC.handleDrawingTapForTesting(at: mainChartPoint(upperV))     // 画一条**可见**的
        let visibleID = try #require(engine.drawings.last?.id)
        // 再注入一条价位远在视口外的（用注入而非画，因为画不出一条自己看不见的线）
        // ⚠️ `revealTick: 0`（实测同款修法，见 DrawingEditRouterTests.makeSelected 头注）：`makeRig()` 的
        // preview() 引擎 tick 恒 0，`makeStyledHLine` 默认 `revealTick: 7`——不传会让这条线在
        // `visibleDrawings`（D40）那一步就被判「未揭示」而滤掉，本断言会因为「结构性不可见」而不是
        // 「几何超出视口」变成 false，测不出 Coordinator 的几何刷新路径本身。
        engine.injectDrawingsForTesting(engine.drawings + [
            makeStyledHLine(id: "FAR", revealTick: 0, period: engine.upperPanel.period,
                            candleIndex: 0, price: 1_000_000)])
        engine.drawingSession.setMode(.select)

        engine.drawingSession.setSelection(id: visibleID, panel: .upper)
        upperC.rebuildRenderState(bounds: bounds)
        await drainMainQueue()
        #expect(engine.drawingSession.selectionGeometryVisible == true)

        engine.drawingSession.setSelection(id: "FAR", panel: .upper)
        upperC.rebuildRenderState(bounds: bounds)
        await drainMainQueue()
        #expect(engine.drawingSession.selectionGeometryVisible == false,
                "Coordinator 没有按真实视口把提示改回来 —— 平移到线看不见时控件不会变灰（验收 #18c）")
    }

    /// 排空 main queue：`rebuildRenderState` 用 `DispatchQueue.main.async` 延后写提示
    /// （视图更新期不得改 @Observable），必须等那一跳真的执行完再断言。
    private func drainMainQueue() async {
        await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } }
    }

    // MARK: - codex R2-M2 fix：瞬态零尺寸 bounds 早退必须让本面板 mapper 失效（不安全方向：可能放行不可逆删除）

    /// `rebuildRenderState(bounds: .zero)` 复现的是 spec `:195` 注释点名的真实路径——SwiftUI 在
    /// 导航/分屏/旋转过渡期会发来一次瞬态零尺寸 update。修复前：这条早退发生在 mapper 发布（`:227`）
    /// **之前** → `DrawingSession.viewportMappers` 保留上一帧的旧值 → 几何门拿陈旧视口误判「仍可见」
    /// → `canDelete`/`applyStyle` 可能放行、`deleteSelected` 可能真删掉一条当下判不了几何的线（不可逆）。
    /// 本条**只有 Catalyst 能测**：`ChartContainerView.Coordinator.rebuildRenderState` 整个类型
    /// `#if canImport(UIKit)` 门控，host `swift test` 根本不编译这个文件。
    @Test("codex R2-M2 fix：瞬态零尺寸 bounds → 该面板 mapper 失效，几何门 fail-closed，写入路由零改动")
    func invalidBoundsClearsMapperAndFailsClosedForDeleteAndStyle() throws {
        let (engine, upperC, _, upperV, _) = makeRig()
        engine.toggleDrawingMode()
        let p = mainChartPoint(upperV)
        upperC.handleDrawingTapForTesting(at: p)                    // 画线态落一条可见的
        let id = try #require(engine.drawings.last?.id)
        engine.drawingSession.setMode(.select)
        upperC.handleDrawingTapForTesting(at: p)                    // 选择态命中它
        #expect(engine.drawingSession.selectedDrawingID == id)      // 前提成立
        #expect(DrawingEditRouter.canDelete(engine: engine) == true, "前提自足：起点是可删的")
        #expect(engine.drawingSession.viewportMapper(for: .upper) != nil)   // 前提：此刻有有效 mapper

        upperC.rebuildRenderState(bounds: .zero)                    // 瞬态零尺寸（导航/分屏/旋转过渡）

        #expect(engine.drawingSession.viewportMapper(for: .upper) == nil,
                "无效 bounds 必须清掉本面板 mapper，不留旧值——这是本条 finding 的核心")
        #expect(DrawingEditRouter.canDelete(engine: engine) == false,
                "没有当前有效视口 ⇒ 判不了几何 ⇒ fail-closed")
        #expect(DrawingEditRouter.canEditStyle(engine: engine) == false)

        let rev = engine.drawingsRevision
        let before = engine.drawings
        var s = DrawingEditRouter.panelStyle(engine: engine); s.thickness = 9
        #expect(DrawingEditRouter.applyStyle(s, engine: engine) == false)
        #expect(DrawingEditRouter.deleteSelected(engine: engine) == false,
                "不安全方向：陈旧视口绝不许被写入路由当成乐观放行——这是不可逆删除")
        #expect(engine.drawings == before, "零改动")
        #expect(engine.drawingsRevision == rev)
        #expect(engine.drawingSession.selectedDrawingID == id, "选中原样保留（membership 仍成立，不是被夺走）")

        // 零→有效后续 layout 仍会重建（防「clear 之后再也发不出 mapper」这类过度修复）
        upperC.rebuildRenderState(bounds: bounds)
        #expect(engine.drawingSession.viewportMapper(for: .upper) != nil,
                "bounds 恢复有效后必须能重新发布 mapper —— 早退只影响当帧，不是永久锁死")
        #expect(DrawingEditRouter.canDelete(engine: engine) == true)
    }

    // MARK: - P1c-4：.trend 第 1 锚即时进 renderState、第 2 锚提交选中；N6 跨面板落第 2 锚丢第 1 锚

    @Test("P1c-4 N1 / N2 / N6: .trend 第 1 下不提交且 renderState 带出 pendingAnchors，第 2 下提交并选中，跨面板落第 2 锚丢第 1 锚")
    func trendTwoTapCommitAndCrossPanelDiscard() throws {
        let (engine, upperC, lowerC, upperV, lowerV) = makeRig()
        engine.beginDrawingSession(tool: .trend)

        let p1 = mainChartPoint(upperV)
        upperC.handleDrawingTapForTesting(at: p1)
        #expect(engine.drawings.isEmpty, "第 1 下不提交")
        #expect(upperV.renderState.pendingAnchors.count == 1, "第 1 下后必须同步重建 renderState 带出 pendingAnchors")
        #expect(lowerV.renderState.pendingAnchors.isEmpty)

        // N6：切去下面板落第 2 锚 → 上面板第 1 锚丢弃、仍不提交、下面板 renderState 带 1 锚
        let pLower1 = mainChartPoint(lowerV)
        lowerC.handleDrawingTapForTesting(at: pLower1)
        #expect(engine.drawings.isEmpty)
        #expect(engine.drawingSession.pendingAnchors.count == 1)
        #expect(engine.drawingSession.pendingAnchorPanel == .lower)
        #expect(lowerV.renderState.pendingAnchors.count == 1)
        upperC.rebuildRenderState(bounds: bounds)
        #expect(upperV.renderState.pendingAnchors.isEmpty)

        // 在下面板同一可见 K 线不同价位落第 2 锚 → 满 2 锚提交 + 清 pending + 自动选中
        let pLower2 = CGPoint(x: pLower1.x, y: pLower1.y + 24)
        lowerC.handleDrawingTapForTesting(at: pLower2)
        #expect(engine.drawings.count == 1)
        let first = try #require(engine.drawings.first)
        #expect(first.toolType == .trend)
        #expect(engine.drawingSession.pendingAnchors.isEmpty)
        #expect(engine.drawingSession.selectedDrawingID == first.id)
        #expect(lowerV.renderState.pendingAnchors.isEmpty)
    }

    // MARK: - P1c-5：.channel 3 锚与 .rect 2 锚真 Coordinator 落点提交与自动选中

    @Test("P1c-5 N1 / N2 / N6: .channel 第 1/2 下不提交且带出 pendingAnchors，第 3 下提交选中；跨面板丢 pending")
    func channelThreeTapCommitAndCrossPanelDiscard() throws {
        let (engine, upperC, lowerC, upperV, lowerV) = makeRig()
        engine.holdOrObserve(panel: .upper)
        engine.holdOrObserve(panel: .upper)
        upperC.rebuildRenderState(bounds: bounds)
        lowerC.rebuildRenderState(bounds: bounds)
        engine.beginDrawingSession(tool: .channel)

        let vp = upperV.renderState.viewport
        #expect(vp.visibleCount >= 2, "前提：推进两步后上面板应至少有 2 根可见 K 线")
        let m = CoordinateMapper(viewport: vp, displayScale: upperV.traitCollection.displayScale)
        let x0 = m.indexToX(vp.startIndex)
        let x1 = m.indexToX(vp.startIndex + 1)
        let midY = vp.mainChartFrame.midY

        // 第 1 锚
        upperC.handleDrawingTapForTesting(at: CGPoint(x: x0, y: midY))
        #expect(engine.drawings.isEmpty)
        #expect(upperV.renderState.pendingAnchors.count == 1)

        // 跨面板落锚丢第 1 锚
        lowerC.handleDrawingTapForTesting(at: mainChartPoint(lowerV))
        #expect(engine.drawings.isEmpty)
        #expect(engine.drawingSession.pendingAnchorPanel == .lower)
        #expect(engine.drawingSession.pendingAnchors.count == 1)

        // 回到上面板连续落满 3 锚
        upperC.handleDrawingTapForTesting(at: CGPoint(x: x0, y: midY - 20))
        #expect(engine.drawings.isEmpty)
        #expect(upperV.renderState.pendingAnchors.count == 1)

        upperC.handleDrawingTapForTesting(at: CGPoint(x: x1, y: midY))
        #expect(engine.drawings.isEmpty)
        #expect(upperV.renderState.pendingAnchors.count == 2)

        upperC.handleDrawingTapForTesting(at: CGPoint(x: x0, y: midY + 30))
        #expect(engine.drawings.count == 1)
        let created = try #require(engine.drawings.first)
        #expect(created.toolType == .channel)
        #expect(created.anchors.count == 3)
        #expect(engine.drawingSession.pendingAnchors.isEmpty)
        #expect(engine.drawingSession.selectedDrawingID == created.id)
        #expect(upperV.renderState.pendingAnchors.isEmpty)
    }

    @Test("P1c-5: .rect 第 1 下不提交且带出 pendingAnchors，第 2 下提交并选中")
    func rectTwoTapCommitAndAutoSelect() throws {
        let (engine, upperC, _, upperV, _) = makeRig()
        engine.holdOrObserve(panel: .upper)
        engine.holdOrObserve(panel: .upper)
        upperC.rebuildRenderState(bounds: bounds)
        engine.beginDrawingSession(tool: .rect)

        let vp = upperV.renderState.viewport
        #expect(vp.visibleCount >= 2, "前提：推进两步后上面板应至少有 2 根可见 K 线")
        let m = CoordinateMapper(viewport: vp, displayScale: upperV.traitCollection.displayScale)
        let x0 = m.indexToX(vp.startIndex)
        let x1 = m.indexToX(vp.startIndex + 1)
        let midY = vp.mainChartFrame.midY

        upperC.handleDrawingTapForTesting(at: CGPoint(x: x0, y: midY - 20))
        #expect(engine.drawings.isEmpty)
        #expect(upperV.renderState.pendingAnchors.count == 1)

        upperC.handleDrawingTapForTesting(at: CGPoint(x: x1, y: midY + 20))
        #expect(engine.drawings.count == 1)
        let created = try #require(engine.drawings.first)
        #expect(created.toolType == .rect)
        #expect(created.anchors.count == 2)
        #expect(engine.drawingSession.pendingAnchors.isEmpty)
        #expect(engine.drawingSession.selectedDrawingID == created.id)
        #expect(upperV.renderState.pendingAnchors.isEmpty)
    }

    @Test("P1c-6: .polyline 第 1/2/3 下不自动提交且激活 4 键画制草稿态，finishPolylineDraft 后提交选中并退出草稿")
    func polylineMultiTapPendingAndFinishCommit() throws {
        let (engine, upperC, _, upperV, _) = makeRig()
        engine.holdOrObserve(panel: .upper)
        engine.holdOrObserve(panel: .upper)
        upperC.rebuildRenderState(bounds: bounds)
        engine.beginDrawingSession(tool: .polyline)

        let vp = upperV.renderState.viewport
        #expect(vp.visibleCount >= 2)
        let m = CoordinateMapper(viewport: vp, displayScale: upperV.traitCollection.displayScale)
        let x0 = m.indexToX(vp.startIndex)
        let x1 = m.indexToX(vp.startIndex + 1)
        let midY = vp.mainChartFrame.midY

        upperC.handleDrawingTapForTesting(at: CGPoint(x: x0, y: midY - 15))
        #expect(engine.drawings.isEmpty)
        #expect(engine.drawingSession.isPolylineDraftActive == true)
        #expect(upperV.renderState.pendingAnchors.count == 1)

        upperC.handleDrawingTapForTesting(at: CGPoint(x: x1, y: midY + 15))
        upperC.handleDrawingTapForTesting(at: CGPoint(x: x0, y: midY + 40))
        #expect(engine.drawings.isEmpty)
        #expect(upperV.renderState.pendingAnchors.count == 3)

        #expect(DrawingEditRouter.finishPolylineDraft(engine: engine) == true)
        upperC.rebuildRenderState(bounds: bounds)
        #expect(engine.drawings.count == 1)
        let created = try #require(engine.drawings.first)
        #expect(created.toolType == .polyline)
        #expect(created.anchors.count == 3)
        #expect(engine.drawingSession.isPolylineDraftActive == false)
        #expect(engine.drawingSession.selectedDrawingID == created.id)
        #expect(upperV.renderState.pendingAnchors.isEmpty)
    }

    @Test("P1c-6 同墨外环全工具生效：.draw 提交后 renderState 标示最新锚点；.select 点趋势线节点切选中态且禁删单节点")
    func drawCommitAndSelectNodeHighlightAcrossNonPolylineTools() throws {
        let (engine, upperC, _, upperV, _) = makeRig()
        engine.holdOrObserve(panel: .upper)
        engine.holdOrObserve(panel: .upper)
        upperC.rebuildRenderState(bounds: bounds)

        // 1) .draw 水平线提交后，renderState.selectedNodeIndex == 0（同时 session.selectedNodeIndex 仍为 nil）
        engine.beginDrawingSession(tool: .horizontal)
        upperC.handleDrawingTapForTesting(at: mainChartPoint(upperV))
        try #require(engine.drawings.count == 1)
        #expect(upperV.renderState.selectedNodeIndex == 0)
        #expect(engine.drawingSession.selectedNodeIndex == nil)

        // 2) .draw 趋势线落 1 锚后提交第 2 锚，renderState.selectedNodeIndex == 1
        engine.beginDrawingSession(tool: .trend)
        let vp = upperV.renderState.viewport
        let m = CoordinateMapper(viewport: vp, displayScale: upperV.traitCollection.displayScale)
        let x0 = m.indexToX(vp.startIndex)
        let x1 = m.indexToX(vp.startIndex + 1)
        let midY = vp.mainChartFrame.midY
        upperC.handleDrawingTapForTesting(at: CGPoint(x: x0, y: midY - 20))
        #expect(upperV.renderState.selectedNodeIndex == nil) // 落新 pending 时旧线外环已清
        upperC.handleDrawingTapForTesting(at: CGPoint(x: x1, y: midY + 20))
        try #require(engine.drawings.count == 2)
        #expect(upperV.renderState.selectedNodeIndex == 1)

        // 3) .select 态点趋势线先选中线、再点节点 0 → 置 selectedNodeIndex == 0，但删单节点仍禁止
        engine.drawingSession.setMode(.select)
        upperC.rebuildRenderState(bounds: bounds)
        upperC.handleDrawingTapForTesting(at: CGPoint(x: x0, y: midY - 20))
        #expect(engine.drawingSession.selectedDrawingID == engine.drawings[1].id)
        #expect(engine.drawingSession.selectedNodeIndex == nil)

        upperC.handleDrawingTapForTesting(at: CGPoint(x: x0, y: midY - 20))
        #expect(engine.drawingSession.selectedNodeIndex == 0)
        #expect(upperV.renderState.selectedNodeIndex == 0)
        #expect(!DrawingEditRouter.shouldOfferSingleNodeDelete(engine: engine))
    }

    @Test("P2a 端到端交互：黄金率 2 锚落点提交（默认 .straight 投影为 .segment + 自动选中）与波浪尺 3 锚落点提交")
    func goldenTwoAnchorAndWaveThreeAnchorEndToEndCommit() throws {
        let (engine, upperC, _, upperV, _) = makeRig()
        engine.holdOrObserve(panel: .upper)
        engine.holdOrObserve(panel: .upper)
        upperC.rebuildRenderState(bounds: bounds)

        let vp = upperV.renderState.viewport
        let m = CoordinateMapper(viewport: vp, displayScale: upperV.traitCollection.displayScale)
        let x0 = m.indexToX(vp.startIndex)
        let x1 = m.indexToX(vp.startIndex + 1)
        let midY = vp.mainChartFrame.midY

        // 1) GoldenRatioTool (2 锚)
        engine.beginDrawingSession(tool: .golden)
        upperC.handleDrawingTapForTesting(at: CGPoint(x: x0, y: midY + 25))
        #expect(engine.drawingSession.pendingAnchors.count == 1)
        #expect(engine.drawings.isEmpty)

        upperC.handleDrawingTapForTesting(at: CGPoint(x: x1, y: midY - 25))
        #expect(engine.drawingSession.pendingAnchors.isEmpty)
        let golden = try #require(engine.drawings.first)
        #expect(golden.toolType == .golden)
        #expect(golden.anchors.count == 2)
        #expect(golden.lineSubType == .segment)
        #expect(engine.drawingSession.selectedDrawingID == golden.id)
        #expect(upperV.renderState.selectedNodeIndex == 1)

        // D174 2A：画完仍留在 .draw 态，直接按住节点 0 拖动微调，拖动中与松手后均在节点 0 显示 ◎
        #expect(engine.drawingSession.mode == .draw)
        let node0Pt = CGPoint(x: m.indexToX(golden.anchors[0].candleIndex), y: m.priceToY(golden.anchors[0].price))
        let originalPrice0 = golden.anchors[0].price
        upperC.captureNodeDragCandidateForTesting(at: node0Pt)
        #expect(upperC.acceptNodeDragCandidateForTesting() == true)
        upperC.handleNodeDragForTesting(translation: .zero, phase: .began)
        #expect(DrawingEditRouter.nodeDragInFlight(engine: engine) == true)
        #expect(upperV.renderState.selectedNodeIndex == 0)
        upperC.handleNodeDragForTesting(translation: CGPoint(x: 0, y: -20), phase: .changed)
        #expect(upperV.renderState.selectedNodeIndex == 0)
        upperC.handleNodeDragForTesting(translation: CGPoint(x: 0, y: -20), phase: .ended)
        #expect(DrawingEditRouter.nodeDragInFlight(engine: engine) == false)
        #expect(engine.drawingSession.mode == .draw)
        #expect(upperV.renderState.selectedNodeIndex == 0)
        #expect(engine.drawings[0].anchors[0].price > originalPrice0)

        // 再轻点空白即可无缝连续画下一条（落 1 锚期间拖旧节点门控自动关闭）
        upperC.handleDrawingTapForTesting(at: CGPoint(x: x0, y: midY + 15))
        #expect(engine.drawingSession.pendingAnchors.count == 1)
        upperC.captureNodeDragCandidateForTesting(at: node0Pt)
        #expect(upperC.acceptNodeDragCandidateForTesting() == false)
        engine.drawingSession.discardPendingAnchors()
        upperC.rebuildRenderState(bounds: bounds)

        // 2) WaveRulerTool (3 锚)
        engine.beginDrawingSession(tool: .wave)
        upperC.handleDrawingTapForTesting(at: CGPoint(x: x0, y: midY + 30))
        #expect(engine.drawingSession.pendingAnchors.count == 1)
        #expect(engine.drawings.count == 1)

        upperC.handleDrawingTapForTesting(at: CGPoint(x: x1, y: midY - 20))
        #expect(engine.drawingSession.pendingAnchors.count == 2)
        #expect(engine.drawings.count == 1)

        upperC.handleDrawingTapForTesting(at: CGPoint(x: x0, y: midY + 10))
        #expect(engine.drawingSession.pendingAnchors.isEmpty)
        #expect(engine.drawings.count == 2)
        let wave = try #require(engine.drawings.last)
        #expect(wave.toolType == .wave)
        #expect(wave.anchors.count == 3)
        #expect(wave.lineSubType == .segment)
        #expect(engine.drawingSession.selectedDrawingID == wave.id)
        #expect(upperV.renderState.selectedNodeIndex == 2)

        // 3) .select 态拖动波浪尺节点 0：拖动期间 ◎ 跟随节点 0（不污染 session.selectedNodeIndex），松手后清空
        engine.drawingSession.setMode(.select)
        engine.drawingSession.setSelection(id: wave.id, panel: .upper)
        upperC.rebuildRenderState(bounds: bounds)
        #expect(upperV.renderState.selectedNodeIndex == nil)

        let waveNode0Pt = CGPoint(x: m.indexToX(wave.anchors[0].candleIndex), y: m.priceToY(wave.anchors[0].price))
        upperC.captureNodeDragCandidateForTesting(at: waveNode0Pt)
        #expect(upperC.acceptNodeDragCandidateForTesting() == true)
        upperC.handleNodeDragForTesting(translation: .zero, phase: .began)
        #expect(engine.drawingSession.selectedNodeIndex == nil)
        #expect(upperV.renderState.selectedNodeIndex == 0)
        upperC.handleNodeDragForTesting(translation: CGPoint(x: 0, y: -15), phase: .changed)
        #expect(upperV.renderState.selectedNodeIndex == 0)
        upperC.handleNodeDragForTesting(translation: CGPoint(x: 0, y: -15), phase: .ended)
        #expect(engine.drawingSession.selectedNodeIndex == nil)
        #expect(upperV.renderState.selectedNodeIndex == nil)
    }
}
#endif
