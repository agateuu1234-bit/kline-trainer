// ios/Contracts/Tests/KlineTrainerContractsTests/TrainingEngineDrawingSessionTests.swift
// Spec: 2026-07-10-drawing-tools-P1b-split-addendum.md §3.1.2 / §3.3（#2 #4 #4b）+ plan D45。
// D42 全局会话（两面板同时可画、互斥模型退役）+ 不变量「drawingModeActive ⇔ 两面板 .drawing」。
import CoreGraphics        // CGRect（本包不 re-export CoreGraphics；漏了整包编译不过，codex plan-R2-medium）
import Foundation          // URL/FileManager（N23a 源码守卫：调用图扫描 Sources/）
import Testing
@testable import KlineTrainerContracts

@Suite("TrainingEngine × DrawingSession：全局画线会话 + 不变量")
@MainActor
struct TrainingEngineDrawingSessionTests {

    /// 不变量（本期唯一真相判据）：会话开 ⇔ 两面板都在 .drawing。
    private func assertInvariant(_ e: TrainingEngine, sourceLocation: SourceLocation = #_sourceLocation) {
        let on = e.drawingSession.drawingModeActive
        #expect(e.isDrawingActive(on: .upper) == on, sourceLocation: sourceLocation)
        #expect(e.isDrawingActive(on: .lower) == on, sourceLocation: sourceLocation)
    }

    // MARK: N23a 源码守卫 helper（Task 5：append 家族信任边界，调用图 D67）
    // PR-2 Task 2：`contractsDir` / `allSwiftFilesUnderSources()` / `trainingEnginePath` 三个 suite 私有版本
    // 已删除，改用 SourceGuardScanner.swift 里的共享顶层函数（`contractsDirForGuards` / `allSwiftFilesUnderSources()` /
    // `trainingEnginePath`）——同一份判据两个 suite 共用，不许再抄局部副本。

    @Test("D42：开画线模式 → **两个面板**同时进 .drawing（互斥模型已退役）")
    func toggleOnArmsBothPanels() {
        let e = TrainingEngine.preview()
        e.recordRenderBounds(CGRect(x: 0, y: 0, width: 320, height: 480), panel: .upper)
        e.recordRenderBounds(CGRect(x: 0, y: 0, width: 320, height: 480), panel: .lower)
        e.toggleDrawingMode()
        #expect(e.drawingSession.drawingModeActive == true)
        #expect(e.drawingSession.activeDrawingTool == .horizontal)
        #expect(e.isDrawingActive(on: .upper) == true)
        #expect(e.isDrawingActive(on: .lower) == true)      // ← 改造前只有 activePanel 那一个
        assertInvariant(e)
    }

    @Test("再 toggle → 关会话 + 两面板退出 .drawing + pending 丢弃")
    func toggleOffEndsSession() {
        let e = TrainingEngine.preview()
        e.recordRenderBounds(CGRect(x: 0, y: 0, width: 320, height: 480), panel: .upper)
        e.recordRenderBounds(CGRect(x: 0, y: 0, width: 320, height: 480), panel: .lower)
        e.toggleDrawingMode()
        e.drawingSession.addAnchor(DrawingAnchor(period: .m3, candleIndex: 1, price: 10), panel: .upper)
        e.toggleDrawingMode()
        #expect(e.drawingSession.drawingModeActive == false)
        #expect(e.drawingSession.activeDrawingTool == nil)
        #expect(e.drawingSession.pendingAnchors.isEmpty)
        assertInvariant(e)
    }

    @Test("D45：买入 → 隐式退出画线会话（不变量不漂移：不会「钮还亮着但画不了」）")
    func buyEndsDrawingSession() {
        let e = TrainingEngine.preview()
        e.recordRenderBounds(CGRect(x: 0, y: 0, width: 320, height: 480), panel: .upper)
        e.recordRenderBounds(CGRect(x: 0, y: 0, width: 320, height: 480), panel: .lower)
        e.toggleDrawingMode()
        e.drawingSession.addAnchor(DrawingAnchor(period: .m3, candleIndex: 1, price: 10), panel: .upper)
        _ = e.buy(panel: .upper, shares: 100)
        #expect(e.drawingSession.drawingModeActive == false)
        #expect(e.drawingSession.pendingAnchors.isEmpty)
        assertInvariant(e)                                   // ← 核心：会话与面板 mode 同生同死
    }

    @Test("D45：持有/观察（复盘「下一根」同路径）→ 隐式退出画线会话")
    func holdEndsDrawingSession() {
        let e = TrainingEngine.preview()
        e.recordRenderBounds(CGRect(x: 0, y: 0, width: 320, height: 480), panel: .upper)
        e.recordRenderBounds(CGRect(x: 0, y: 0, width: 320, height: 480), panel: .lower)
        e.toggleDrawingMode()
        e.holdOrObserve(panel: .upper)
        #expect(e.drawingSession.drawingModeActive == false)
        assertInvariant(e)
    }

    // ⚠️ 这两个测试**必须**用 `engineMultiPeriod()`，**不能**用 `TrainingEngine.preview()`：
    // preview 的 allCandles 只有 .m3/.m60/.daily（**没有 .m15**），当前组合 (.m60,.daily) 无论
    // toSmaller（→ 需 .m15）还是 toLarger（→ 需 .weekly）都会撞 switchPeriodCombo 的「target 周期无数据 → no-op」
    // 守卫 → **加不加画线守卫都 no-op**，测试恒绿 = 假守卫，什么也没测到。
    // engineMultiPeriod() 备了 .m15/.m60/.daily，(.m60,.daily) --toSmaller--> (.m15,.m60) 是能真切成功的。

    @Test("D31 真变化：画线时切周期 → **只丢 pending**（工具/会话/两面板 .drawing 全部存活）")
    func realPeriodChangeDiscardsOnlyPendingAnchors() {
        let (e, _) = TrainingEngineInteractionTests.engineMultiPeriod()
        e.recordRenderBounds(CGRect(x: 0, y: 0, width: 320, height: 480), panel: .upper)
        e.recordRenderBounds(CGRect(x: 0, y: 0, width: 320, height: 480), panel: .lower)
        e.toggleDrawingMode()                                    // 会话开：两面板 .drawing，工具 .horizontal
        e.drawingSession.addAnchor(DrawingAnchor(period: .m60, candleIndex: 1, price: 10), panel: .upper)
        #expect(e.drawingSession.pendingAnchors.count == 1)      // 前置：确实攒着 pending

        e.switchPeriodCombo(direction: .toSmaller)               // (.m60,.daily) → (.m15,.m60) 真的能切成功

        #expect(e.upperPanel.period == .m15)                     // 周期真的变了（防假绿：不是撞 no-op 守卫）
        #expect(e.lowerPanel.period == .m60)
        #expect(e.drawingSession.pendingAnchors.isEmpty)         // pending 被丢
        #expect(e.drawingSession.pendingAnchorPanel == nil)
        #expect(e.drawingSession.activeDrawingTool == .horizontal)   // ⭐工具存活（不是 cancel/deactivate 语义）
        #expect(e.drawingSession.drawingModeActive == true)          // ⭐会话存活
        #expect(e.drawings.isEmpty)                              // 丢 pending 不产生画线
        assertInvariant(e)                                       // ⭐两面板重新回到 .drawing
    }

    // P1c 第 3 片 Task 11（N8）：host-pure——只碰 `engine`/`drawingSession`，不需要 Coordinator/UIKit，
    // 与上面 N8 周边既有的「D31 真变化」系列测试同夹具/同纪律（`engineMultiPeriod()` + `.toSmaller`，
    // 原因同 `:76-80` 的既有警告：`preview()` 两个方向都会撞「目标周期无数据 → no-op」恒绿）。
    @Test("N8：画线时切周期**真的变了** → 正在进行的节点拖动**作废**（D138 末行，与「第二根手指→就地定住」刻意不同）")
    func realPeriodChangeInvalidatesNodeDrag() {
        let (e, _) = TrainingEngineInteractionTests.engineMultiPeriod()
        e.recordRenderBounds(CGRect(x: 0, y: 0, width: 320, height: 480), panel: .upper)
        e.recordRenderBounds(CGRect(x: 0, y: 0, width: 320, height: 480), panel: .lower)
        e.injectDrawingsForTesting([makeStyledHLine(id: "A", revealTick: 0,
                                                     period: e.upperPanel.period, candleIndex: 0, price: 10)])
        e.toggleDrawingMode()
        e.drawingSession.setMode(.select)
        e.drawingSession.setSelection(id: "A", panel: .upper)

        // 直接构造拖动态（@testable 直调 internal mutator，同 NodeDragRenderOverrideTests 先例）——
        // 不需要真实 Coordinator：本测试只关心 `restoreDrawingSessionAfterPeriodChange` 对
        // `nodeDragOwner`/`nodeDragCurrent`/`drawings`/`drawingsRevision` 的影响。
        let owner = DrawingSession.NodeDragOwner(panel: .upper, drawingID: "A", anchorIndex: 0, grabPoint: .zero)
        e.drawingSession.beginNodeDrag(owner, payload: .single(DrawingAnchor(period: e.upperPanel.period, candleIndex: 0, price: 99)))
        #expect(e.drawingSession.nodeDragOwner != nil, "前提：拖动态确实在进行")
        let drawingsBefore = e.drawings
        let revisionBefore = e.drawingsRevision

        e.switchPeriodCombo(direction: .toSmaller)   // (.m60,.daily) → (.m15,.m60) 真的能切成功

        #expect(e.upperPanel.period == .m15, "防假绿：周期必须真的变了，不是撞了 no-op 守卫")
        #expect(e.lowerPanel.period == .m60)
        #expect(e.drawingSession.nodeDragOwner == nil, "拖动态必须被作废")
        #expect(e.drawingSession.nodeDragCurrent == nil, "两半同生同死（G15）")
        #expect(e.drawings == drawingsBefore, "作废不写：drawings 一个字节不改，不是「就地定住」")
        #expect(e.drawingsRevision == revisionBefore, "作废不产生任何撤销记录")
    }

    @Test("D31 no-op（目标周期无数据）：pending 锚**原样保留** —— 判据是「周期变没变」不是「做没做手势」")
    func noOpPeriodSwitchKeepsPendingAnchors() {
        let (e, _) = TrainingEngineInteractionTests.engineMultiPeriod()   // 只有 m3/m15/m60/daily，无 weekly
        e.recordRenderBounds(CGRect(x: 0, y: 0, width: 320, height: 480), panel: .upper)
        e.recordRenderBounds(CGRect(x: 0, y: 0, width: 320, height: 480), panel: .lower)
        e.toggleDrawingMode()
        e.drawingSession.addAnchor(DrawingAnchor(period: .m60, candleIndex: 1, price: 10), panel: .upper)

        e.switchPeriodCombo(direction: .toLarger)   // 目标 (.daily,.weekly)：weekly 无数据 → no-op

        #expect(e.upperPanel.period == .m60)                     // 前置：确实没变
        #expect(e.lowerPanel.period == .daily)
        #expect(e.drawingSession.pendingAnchors.count == 1)      // ⭐锚没被误杀
        #expect(e.drawingSession.pendingAnchorPanel == .upper)
        #expect(e.drawingSession.activeDrawingTool == .horizontal)
        #expect(e.drawingSession.drawingModeActive == true)
        assertInvariant(e)
    }

    @Test("D31 no-op（周期阶梯边界）：已是最粗组合再往粗切 → 周期不变、pending 不丢")
    func boundaryPeriodSwitchKeepsPendingAnchors() {
        // 全 6 周期 fixture：(.weekly,.monthly) 是阶梯最后一档，再 toLarger 越界 → no-op。
        let e = TrainingEngineActionsTests.comboEngine(upper: .weekly, lower: .monthly)
        e.recordRenderBounds(CGRect(x: 0, y: 0, width: 320, height: 480), panel: .upper)
        e.recordRenderBounds(CGRect(x: 0, y: 0, width: 320, height: 480), panel: .lower)
        e.toggleDrawingMode()
        e.drawingSession.addAnchor(DrawingAnchor(period: .weekly, candleIndex: 0, price: 10), panel: .upper)

        e.switchPeriodCombo(direction: .toLarger)   // 越界 → no-op

        #expect(e.upperPanel.period == .weekly)
        #expect(e.lowerPanel.period == .monthly)
        #expect(e.drawingSession.pendingAnchors.count == 1)      // ⭐边界 no-op 不误杀
        #expect(e.drawingSession.activeDrawingTool == .horizontal)
        #expect(e.drawingSession.drawingModeActive == true)
        assertInvariant(e)
    }

    @Test("D31 no-op（阶梯表出现重复档位）：目标档与当前档相同 → 一切副作用都不许发生、不许裂脑")
    func duplicateComboEntryIsFullyNoOp() {
        // 造不出重复档位的真 fixture（periodCombos 是 private static let）→ 用**等价的可观测判据**：
        // 「目标档 == 当前档」在语义上就是「周期没变」，与边界 no-op 同类。这里锁的是**顺序契约**：
        // no-op 判据必须在 `.periodComboSwitched` 之前，否则面板已被打回 .autoTracking 而会话还开着。
        // 结构侧由下面的源码守卫钉死；行为侧由既有的两条 no-op 测试（边界 / 目标无数据）覆盖同一条早返路径。
        let (e, _) = TrainingEngineInteractionTests.engineMultiPeriod()
        e.recordRenderBounds(CGRect(x: 0, y: 0, width: 320, height: 480), panel: .upper)
        e.recordRenderBounds(CGRect(x: 0, y: 0, width: 320, height: 480), panel: .lower)
        e.toggleDrawingMode()
        e.switchPeriodCombo(direction: .toLarger)     // 目标 (.daily,.weekly)：weekly 无数据 → 早返
        assertInvariant(e)                            // ⭐早返路径不得留下裂脑（会话开着但面板 autoTracking）
        #expect(e.drawingSession.drawingModeActive == true)
    }

    @Test("D32 × D29 联合：画线模式内切周期后，原周期的线不再属于原面板（跟着它的 period 跑）")
    func drawingFollowsItsPeriodAcrossInDrawingPeriodSwitch() {
        let (e, _) = TrainingEngineInteractionTests.engineMultiPeriod()
        e.recordRenderBounds(CGRect(x: 0, y: 0, width: 320, height: 480), panel: .upper)
        e.recordRenderBounds(CGRect(x: 0, y: 0, width: 320, height: 480), panel: .lower)
        e.toggleDrawingMode()
        // 一条画在上面板（当时 .m60）的线。直接构造 DrawingObject：本条测的是 D29 归属判据，
        // 与提交路径无关（提交路径由 ChartContainerViewDrawingSessionTests 覆盖）。
        let line = DrawingObject(toolType: .horizontal,
                                 anchors: [DrawingAnchor(period: .m60, candleIndex: 1, price: 10)],
                                 isExtended: false, panelPosition: 0, revealTick: 0,
                                 lineSubType: .straight)
        #expect(RenderStateBuilder.belongsToPanel(line, panel: .upper,
                                                  upperPeriod: e.upperPanel.period,
                                                  lowerPeriod: e.lowerPanel.period))   // 前置：切之前在上面板

        e.switchPeriodCombo(direction: .toSmaller)     // (.m60,.daily) → (.m15,.m60)：.m60 挪到下面板

        #expect(!RenderStateBuilder.belongsToPanel(line, panel: .upper,
                                                   upperPeriod: e.upperPanel.period,
                                                   lowerPeriod: e.lowerPanel.period))  // ⭐不再渲染在上面板
        #expect(RenderStateBuilder.belongsToPanel(line, panel: .lower,
                                                  upperPeriod: e.upperPanel.period,
                                                  lowerPeriod: e.lowerPanel.period))   // ⭐跟着 .m60 跑到下面板
        assertInvariant(e)
    }

    // MARK: - 1b-i PR-3（D54 clause 3 / D57 表格末行）：切周期 = 结构性不可见 → 清空选中
    // ⚠️ 同 :76-80 的警告：这两个测试**必须**用 `engineMultiPeriod()`，用 `preview()` 会撞
    //    「target 周期无数据 → no-op」守卫 → 恒绿假守卫。

    @Test("N11 扩条：选择态下切周期 —— 选中被清空，但会话/态/两面板武装全部完好（不裂脑）")
    func periodSwitchClearsSelectionWithoutSplitBrain() {
        let (e, _) = TrainingEngineInteractionTests.engineMultiPeriod()
        e.recordRenderBounds(CGRect(x: 0, y: 0, width: 320, height: 480), panel: .upper)
        e.recordRenderBounds(CGRect(x: 0, y: 0, width: 320, height: 480), panel: .lower)
        // 一条 .m60 线：切周期前归**上**面板（upper==.m60），切完 (.m15,.m60) 后归**下**面板
        // —— 正是 D54 clause 3 说的「该线改由另一面板显示」，id 仍在 drawings 里（存在性谓词判"保留"），
        //    但结构归属判"清空"。
        #expect(e.appendDrawing(DrawingObject(
            id: "S", toolType: .horizontal,
            anchors: [DrawingAnchor(period: .m60, candleIndex: 1, price: 10)],
            isExtended: false, panelPosition: 0)) == true)
        e.toggleDrawingMode()                                    // 会话开：两面板 .drawing，工具 .horizontal
        #expect(e.drawingSession.drawingModeActive == true)      // 前提成立（防会话没开→后面断言恒真）
        e.drawingSession.setMode(.select)
        e.drawingSession.setSelection(id: "S", panel: .upper)
        #expect(e.drawingSession.selectedDrawingID == "S")       // 前提成立（防下面恒真）

        e.switchPeriodCombo(direction: .toSmaller)               // (.m60,.daily) → (.m15,.m60) 真的能切成功

        #expect(e.upperPanel.period == .m15)                     // 周期真的变了（防假绿：不是撞 no-op 守卫）
        #expect(e.lowerPanel.period == .m60)
        #expect(e.drawingSession.selectedDrawingID == nil, "结构性不可见 → 必须清空选中（D54 clause 3）")
        #expect(e.drawingSession.selectedPanel == nil)
        #expect(e.drawings.map(\.id) == ["S"], "清的是**选中**，不是那条线本身")
        // 以下四条是 1a-iv + D57 的不变量，本 Task 不得破坏：
        #expect(e.drawingSession.drawingModeActive == true)
        #expect(e.drawingSession.mode == .select, "切周期不改变用户所处的态")
        #expect(e.drawingSession.activeDrawingTool == .horizontal)
        assertInvariant(e)                                       // ⭐两面板重新回到 .drawing
    }

    @Test("D63 对照：不是「任何看不见都清空」—— no-op 的切周期不得碰选中（D31 同一条纪律）")
    func noOpPeriodSwitchKeepsSelection() {
        let (e, _) = TrainingEngineInteractionTests.engineMultiPeriod()
        e.recordRenderBounds(CGRect(x: 0, y: 0, width: 320, height: 480), panel: .upper)
        e.recordRenderBounds(CGRect(x: 0, y: 0, width: 320, height: 480), panel: .lower)
        #expect(e.appendDrawing(DrawingObject(
            id: "S", toolType: .horizontal,
            anchors: [DrawingAnchor(period: .m60, candleIndex: 1, price: 10)],
            isExtended: false, panelPosition: 0)) == true)
        e.toggleDrawingMode()
        e.drawingSession.setMode(.select)
        e.drawingSession.setSelection(id: "S", panel: .upper)
        #expect(e.drawingSession.selectedDrawingID == "S")

        // toLarger：目标 (.daily,.weekly)，engineMultiPeriod 无 .weekly 数据 → D8 守卫 no-op，
        // `restoreDrawingSessionAfterPeriodChange` **根本不被调用**。
        e.switchPeriodCombo(direction: .toLarger)

        #expect(e.upperPanel.period == .m60, "前提：这一次切换确实是 no-op（周期没变）")
        #expect(e.drawingSession.selectedDrawingID == "S", "no-op 的切周期不得碰选中（D31 同一条纪律）")
        #expect(e.drawingSession.selectedPanel == .upper)
        assertInvariant(e)
    }

    @Test("codex plan-R9：零 render bounds（首帧未布局）下开会话 —— 不变量仍成立，绝不出现「钮亮着但画不了」")
    func beginSessionWithZeroBoundsKeepsInvariant() {
        let e = TrainingEngine.preview()          // 故意**不**调 recordRenderBounds → bounds 全是 .zero
        e.toggleDrawingMode()
        // 事务性：要么两面板都进 .drawing 且会话开；要么全都没开。**不允许**一半一半。
        assertInvariant(e)
        if e.drawingSession.drawingModeActive {
            #expect(e.drawingSession.activeDrawingTool == .horizontal)
        } else {
            #expect(e.drawingSession.activeDrawingTool == nil)   // 回滚干净：工具不残留
            #expect(e.drawingSession.pendingAnchors.isEmpty)
        }
    }

    @Test("codex plan-R9：只有一个面板有 render bounds —— 同样不许出现半开状态")
    func beginSessionWithOneSidedBoundsKeepsInvariant() {
        let e = TrainingEngine.preview()
        e.recordRenderBounds(CGRect(x: 0, y: 0, width: 320, height: 480), panel: .upper)   // 只给上面板
        e.toggleDrawingMode()
        assertInvariant(e)                        // 会话开 ⇔ **两个**面板都在 .drawing
    }

    @Test("endDrawingSessionIfActive 幂等：未开会话时调用不炸、不改任何状态")
    func endSessionIsIdempotent() {
        let e = TrainingEngine.preview()
        e.endDrawingSessionIfActive()
        e.endDrawingSessionIfActive()
        #expect(e.drawingSession.drawingModeActive == false)
        assertInvariant(e)
    }

    @Test("D42/#4b：切 activePanel 是纯 View 状态 —— 引擎**没有**任何按 activePanel 取消画线的 API")
    func noActivePanelScopedCancelAPI() {
        let e = TrainingEngine.preview()
        e.recordRenderBounds(CGRect(x: 0, y: 0, width: 320, height: 480), panel: .upper)
        e.recordRenderBounds(CGRect(x: 0, y: 0, width: 320, height: 480), panel: .lower)
        e.toggleDrawingMode()
        e.drawingSession.addAnchor(DrawingAnchor(period: .m3, candleIndex: 1, price: 10), panel: .upper)
        // 切下单目标面板在 TrainingView 里只是改 @State activePanel —— 引擎不参与、pending 与会话原封不动。
        // （toggleDrawingExclusive 已删除；本测试锁死「引擎无 activePanel 语义」这一事实。）
        #expect(e.drawingSession.drawingModeActive == true)
        #expect(e.drawingSession.pendingAnchors.count == 1)
        #expect(e.drawingSession.pendingAnchorPanel == .upper)
        assertInvariant(e)
    }

    // MARK: 两个 HIGH finding 的回归锁：cancelDrawingAllPanels 不再是 no-op / activateDrawingTool 不再造裂脑

    @Test("finding-1 回归：cancelDrawingAllPanels 在会话 ACTIVE 时**不是** no-op —— 整场收干净")
    func cancelAllPanelsEndsActiveSession() {
        let e = TrainingEngine.preview()
        e.recordRenderBounds(CGRect(x: 0, y: 0, width: 320, height: 480), panel: .upper)
        e.recordRenderBounds(CGRect(x: 0, y: 0, width: 320, height: 480), panel: .lower)
        e.toggleDrawingMode()                                // 会话 ACTIVE，两面板 .drawing
        e.drawingSession.addAnchor(DrawingAnchor(period: .m3, candleIndex: 1, price: 10), panel: .upper)
        #expect(e.drawingSession.drawingModeActive == true)  // 前置：确实开着（不是测了个已关的假绿）

        e.cancelDrawingAllPanels()                            // 本方法曾在会话 ACTIVE 时静默 no-op（finding-1）

        #expect(e.drawingSession.drawingModeActive == false)  // 会话真被关了
        #expect(e.drawingSession.activeDrawingTool == nil)
        #expect(e.drawingSession.pendingAnchors.isEmpty)
        #expect(e.isDrawingActive(on: .upper) == false)       // 两面板都退出 .drawing
        #expect(e.isDrawingActive(on: .lower) == false)
        assertInvariant(e)
    }

    @Test("finding-2 回归：公共 activateDrawingTool(panel:) 不再造裂脑 —— 两面板同进 .drawing + 会话同步为真")
    func publicActivateDrawingToolArmsBothPanelsNoSplitBrain() {
        let e = TrainingEngine.preview()
        e.recordRenderBounds(CGRect(x: 0, y: 0, width: 320, height: 480), panel: .upper)
        e.recordRenderBounds(CGRect(x: 0, y: 0, width: 320, height: 480), panel: .lower)

        // .trend 尚未实现（公共入口 fail-closed，whole-branch R2-high）；本测试测的是「公共入口不造裂脑」，
        // 与具体工具无关，改用已实现的 .horizontal 即可复现同一回归场景。
        e.activateDrawingTool(.horizontal, panel: .upper)     // 曾经只武装 upper（finding-2 裂脑：panel 侧 true，会话侧 false）

        #expect(e.drawingSession.drawingModeActive == true)   // 会话真相同步跟上，不是「面板亮了会话没开」
        #expect(e.isDrawingActive(on: .upper) == true)
        #expect(e.isDrawingActive(on: .lower) == true)        // lower 没被落下
        #expect(e.drawingSession.activeDrawingTool == .horizontal)
        assertInvariant(e)
    }

    // MARK: whole-branch R2-high 回归锁：公共入口对「未实现工具」fail-closed（不再卡死画不出线的会话）

    @Test("whole-branch R2-high 回归：beginDrawingSession(未实现工具) fail-closed —— 不开会话、不留半武装残留")
    func beginDrawingSessionRejectsUnimplementedTool() {
        let e = TrainingEngine.preview()
        e.recordRenderBounds(CGRect(x: 0, y: 0, width: 320, height: 480), panel: .upper)
        e.recordRenderBounds(CGRect(x: 0, y: 0, width: 320, height: 480), panel: .lower)

        e.beginDrawingSession(tool: .ray)    // .ray 未实现（DefaultDrawingInputController）

        #expect(e.drawingSession.drawingModeActive == false)
        #expect(e.drawingSession.activeDrawingTool == nil)
        #expect(e.drawingSession.pendingAnchors.isEmpty)
        #expect(e.isDrawingActive(on: .upper) == false)   // 两面板都没被半武装
        #expect(e.isDrawingActive(on: .lower) == false)
        assertInvariant(e)
    }

    @Test("whole-branch R2-high 回归：公共 activateDrawingTool(未实现工具) 同样 fail-closed（继承 beginDrawingSession 的守卫）")
    func activateDrawingToolRejectsUnimplementedTool() {
        let e = TrainingEngine.preview()
        e.recordRenderBounds(CGRect(x: 0, y: 0, width: 320, height: 480), panel: .upper)
        e.recordRenderBounds(CGRect(x: 0, y: 0, width: 320, height: 480), panel: .lower)

        e.activateDrawingTool(.ray, panel: .upper)

        #expect(e.drawingSession.drawingModeActive == false)
        #expect(e.drawingSession.activeDrawingTool == nil)
        #expect(e.drawingSession.pendingAnchors.isEmpty)
        #expect(e.isDrawingActive(on: .upper) == false)
        #expect(e.isDrawingActive(on: .lower) == false)
        assertInvariant(e)
    }

    // MARK: whole-branch R4-medium 回归锁（1a-iv 升级）：画线期间 resize/旋转 → offset 必须**当场**被归一

    @Test("whole-branch R4-medium 回归（1a-iv 升级）：画线中途转屏/resize → offset **当场**被归一（视口解冻后不再等退出画线才补）")
    func resizeDuringContinuousDrawingIsNormalized() {
        // fixture 必须**真的滚得动**：200 根 m3、起始 tick=150 → 左侧有历史，maxOffset>0。
        let (e, _) = TrainingEnginePanLinkageTests.makeEngine(count: 200, tick: 150)
        let wide = TrainingEnginePanLinkageTests.bounds        // 800×600，makeEngine 已 recordRenderBounds

        // ① 先滚动出一个非零 offset（freeScrolling）
        e.beginPan(panel: .upper)
        e.applyPanOffset(deltaPixels: 300, renderBounds: wide, panel: .upper)
        e.endPan(velocity: 0, renderBounds: wide, panel: .upper)
        #expect(e.upperPanel.offset > 0)                       // 防假绿：确实滚出了 offset

        // ② 进画线模式（会话持续，画完一条也不退出）
        e.toggleDrawingMode()
        #expect(e.isDrawingActive(on: .upper))

        // ③ 画线期间转屏/resize：变窄后 maxOffset 变小，原 offset 越界。
        //    1a-iv 起 `.drawing` 接受 `.offsetApplied` → recordRenderBounds 的归一**当场**生效。
        let narrow = CGRect(x: 0, y: 0, width: 200, height: 480)
        e.recordRenderBounds(narrow, panel: .upper)
        e.recordRenderBounds(narrow, panel: .lower)
        let during = RenderStateBuilder.offsetBounds(engine: e, panel: .upper, bounds: narrow)
        #expect(e.upperPanel.offset <= during.maxOffset)       // 改造前：> maxOffset，要等退出画线才补
        #expect(e.upperPanel.offset >= during.minOffset)
        assertInvariant(e)                                     // 归一不得把面板踢出 .drawing

        // ④ 退出画线后依然合法（会话结束的补跑归一是幂等防御）
        e.toggleDrawingMode()
        let after = RenderStateBuilder.offsetBounds(engine: e, panel: .upper, bounds: narrow)
        #expect(e.upperPanel.offset <= after.maxOffset)
        #expect(e.upperPanel.offset >= after.minOffset)
        assertInvariant(e)
    }

    // MARK: whole-branch R3-high 回归锁：公共「进画线 → 退画线」序列必须真的能退出来（不许卡死）

    @Test("whole-branch R3-high 回归：activateDrawingTool 之后 commitDrawing —— 必须真的退出画线（不是 no-op 卡死）")
    func publicActivateThenCommitActuallyExitsDrawing() {
        let e = TrainingEngine.preview()
        e.recordRenderBounds(CGRect(x: 0, y: 0, width: 320, height: 480), panel: .upper)
        e.recordRenderBounds(CGRect(x: 0, y: 0, width: 320, height: 480), panel: .lower)

        e.activateDrawingTool(.horizontal, panel: .upper)   // 公共入口：开全局会话（两面板武装）
        #expect(e.drawingSession.drawingModeActive == true)

        e.commitDrawing(panel: .upper)                      // 公共既有用法：提交并退出画线 FSM

        // 修复前：fail-closed 守卫让它静默 no-op → 会话还开着、两面板还在 .drawing → 调用者永久卡死。
        #expect(e.drawingSession.drawingModeActive == false)
        #expect(e.drawingSession.activeDrawingTool == nil)
        #expect(e.isDrawingActive(on: .upper) == false)
        #expect(e.isDrawingActive(on: .lower) == false)     // 全局会话：两个面板一起退出
        assertInvariant(e)
    }

    @Test("whole-branch R3-high 回归：activateDrawingTool 之后 cancelDrawing —— 同样必须真的退出画线")
    func publicActivateThenCancelActuallyExitsDrawing() {
        let e = TrainingEngine.preview()
        e.recordRenderBounds(CGRect(x: 0, y: 0, width: 320, height: 480), panel: .upper)
        e.recordRenderBounds(CGRect(x: 0, y: 0, width: 320, height: 480), panel: .lower)

        e.activateDrawingTool(.horizontal, panel: .upper)
        e.drawingSession.addAnchor(DrawingAnchor(period: .m60, candleIndex: 1, price: 10), panel: .upper)

        e.cancelDrawing(panel: .lower)                      // 注意：连「另一个面板」调都得能收干净

        #expect(e.drawingSession.drawingModeActive == false)
        #expect(e.drawingSession.pendingAnchors.isEmpty)    // pending 也收干净，不留残渣
        #expect(e.isDrawingActive(on: .upper) == false)
        #expect(e.isDrawingActive(on: .lower) == false)
        assertInvariant(e)
    }

    @Test("对照（防假绿）：会话未开时 commitDrawing/cancelDrawing 保持原有面板级 FSM 语义（只动被点名的那个面板）")
    func panelLevelFSMSemanticsPreservedWhenNoSession() {
        let e = TrainingEngine.preview()
        e.recordRenderBounds(CGRect(x: 0, y: 0, width: 320, height: 480), panel: .upper)
        e.recordRenderBounds(CGRect(x: 0, y: 0, width: 320, height: 480), panel: .lower)

        e.armPanelForDrawing(.horizontal, panel: .upper)    // 只武装上面板（会话未开）
        #expect(e.drawingSession.drawingModeActive == false)
        #expect(e.isDrawingActive(on: .upper) == true)

        e.commitDrawing(panel: .upper)                      // 会话没开 → 走原面板级语义
        #expect(e.isDrawingActive(on: .upper) == false)
        #expect(e.drawingSession.drawingModeActive == false)
    }

    @Test("对照（防假绿）：beginDrawingSession(.horizontal) 仍能正常开会话 —— 守卫只挡未实现工具，不是焊死整条路径")
    func beginDrawingSessionStillAcceptsImplementedTool() {
        let e = TrainingEngine.preview()
        e.recordRenderBounds(CGRect(x: 0, y: 0, width: 320, height: 480), panel: .upper)
        e.recordRenderBounds(CGRect(x: 0, y: 0, width: 320, height: 480), panel: .lower)

        e.beginDrawingSession(tool: .horizontal)

        #expect(e.drawingSession.drawingModeActive == true)
        #expect(e.drawingSession.activeDrawingTool == .horizontal)
        #expect(e.isDrawingActive(on: .upper) == true)
        #expect(e.isDrawingActive(on: .lower) == true)
        assertInvariant(e)
    }

    // MARK: 1a-iv 视口解冻：画线会话开着时，平移 / 缩放必须真的作用到视口

    @Test("1a-iv：画线会话开着时单指平移真的移动图表（1a-iii 及以前 offset 恒不动）")
    func panMovesChartWhileDrawing() {
        // fixture 必须**真的滚得动**：200 根 m3、起始 tick=150 → 左侧有历史，maxOffset>0。
        let (e, _) = TrainingEnginePanLinkageTests.makeEngine(count: 200, tick: 150)
        let wide = TrainingEnginePanLinkageTests.bounds        // 800×600，makeEngine 已 recordRenderBounds
        e.toggleDrawingMode()
        #expect(e.isDrawingActive(on: .upper))                 // 防假绿：确实在画线态，不是普通滚动
        let before = e.upperPanel.offset

        e.beginPan(panel: .upper)
        e.applyPanOffset(deltaPixels: 120, renderBounds: wide, panel: .upper)

        #expect(e.upperPanel.offset > before)                  // 改造前：恒 == before（reducer 吞）
        e.endPan(velocity: 0, renderBounds: wide, panel: .upper)
        assertInvariant(e)                                     // 平移不得把面板踢出 .drawing
        #expect(e.drawingSession.drawingModeActive == true)
    }

    @Test("1a-iv：画线会话开着时双指缩放真的改变 visibleCount，且走 focus 路径（不右锚跳回最新）")
    func pinchZoomsWhileDrawing() {
        let (e, _) = TrainingEnginePanLinkageTests.makeEngine(count: 200, tick: 150)
        let wide = TrainingEnginePanLinkageTests.bounds
        // 先滚出非零 offset —— 只有此时「右锚(offset=0)」与「focus 保持」才可区分
        e.beginPan(panel: .upper)
        e.applyPanOffset(deltaPixels: 300, renderBounds: wide, panel: .upper)
        e.endPan(velocity: 0, renderBounds: wide, panel: .upper)
        #expect(e.upperPanel.offset > 0)                       // 防假绿

        e.toggleDrawingMode()
        let countBefore = e.upperPanel.visibleCount
        e.applyPinch(scale: 1.0, focusX: wide.midX, phase: .began, panel: .upper)
        e.applyPinch(scale: 2.0, focusX: wide.midX, phase: .changed, panel: .upper)
        e.applyPinch(scale: 2.0, focusX: wide.midX, phase: .ended, panel: .upper)

        #expect(e.upperPanel.visibleCount != countBefore)      // 改造前：恒不变（reducer 吞）
        #expect(e.upperPanel.offset != 0)                      // 走 focus 路径，不是右锚置 0 跳回最新
        assertInvariant(e)
    }

    @Test("1a-iv：画线模式甩动起惯性后，settleDeceleration(initiatedBy:) 必须把两面板都定住（落锚不得对着移动中的视口）")
    func settleDecelerationStopsInertiaOnBothPanels() {
        // ⚠️ fixture 必须**真的滚得动**（codex plan-R6-high）：`engineMultiPeriod()` 只有 2 根 m60 / 1 根 daily，
        // maxOffset≈0 → 惯性根本跑不起来，「惯性在跑」的前置断言会红或被人调松，整条测试变空气。
        let (e, fakes) = TrainingEnginePanLinkageTests.makeEngine(count: 200, tick: 150)
        let bounds = TrainingEnginePanLinkageTests.bounds       // 800×600，makeEngine 已 recordRenderBounds
        #expect(RenderStateBuilder.offsetBounds(engine: e, panel: .upper, bounds: bounds).maxOffset > 0)   // 前置：真有滚动空间
        e.toggleDrawingMode()
        #expect(e.isDrawingActive(on: .upper))                 // 前置：真在画线态

        e.beginPan(panel: .upper)
        e.applyPanOffset(deltaPixels: 200, renderBounds: bounds, panel: .upper)
        e.endPan(velocity: 3000, renderBounds: bounds, panel: .upper)   // 大速度 → 起惯性
        _ = fakes().last?.fire(1.0 / 60.0)
        let mid = e.upperPanel.offset
        _ = fakes().last?.fire(1.0 / 60.0)
        #expect(e.upperPanel.offset != mid)                    // 防假绿：惯性确实在跑（否则本测试测的是空气）

        e.settleDeceleration(initiatedBy: .upper)

        let settledUpper = e.upperPanel.offset
        let settledLower = e.lowerPanel.offset
        for _ in 0..<10 { _ = fakes().last?.fire(1.0 / 60.0) }
        #expect(e.upperPanel.offset == settledUpper)           // ⭐已定住，后续帧不再改 offset
        #expect(e.lowerPanel.offset == settledLower)           // ⭐follower 也不再被联动驱动
        assertInvariant(e)                                     // 定住不得把面板踢出 .drawing
    }

    @Test("1a-iv：甩上面板起惯性后立刻捏合**下**面板 —— 上面板的减速不得再经联动改下面板 offset")
    func pinchOnOnePanelSettlesTheOtherPanelsInertia() {
        // fixture 同上：必须真的滚得动（codex plan-R6-high）
        let (e, fakes) = TrainingEnginePanLinkageTests.makeEngine(count: 200, tick: 150)
        let bounds = TrainingEnginePanLinkageTests.bounds
        #expect(RenderStateBuilder.offsetBounds(engine: e, panel: .upper, bounds: bounds).maxOffset > 0)
        e.toggleDrawingMode()

        e.beginPan(panel: .upper)
        e.applyPanOffset(deltaPixels: 200, renderBounds: bounds, panel: .upper)
        e.endPan(velocity: 3000, renderBounds: bounds, panel: .upper)   // 上面板起惯性
        _ = fakes().last?.fire(1.0 / 60.0)
        let lowerMid = e.lowerPanel.offset
        _ = fakes().last?.fire(1.0 / 60.0)
        #expect(e.lowerPanel.offset != lowerMid)                        // 防假绿：上面板减速确实在经联动驱动下面板

        e.applyPinch(scale: 1.0, focusX: bounds.midX, phase: .began, panel: .lower)   // 捏合**下**面板

        let lowerAtPinchStart = e.lowerPanel.offset
        for _ in 0..<10 { _ = fakes().last?.fire(1.0 / 60.0) }
        #expect(e.lowerPanel.offset == lowerAtPinchStart)               // ⭐上面板的 stale 减速不再动下面板
        assertInvariant(e)
    }

    @Test("1a-iv：在 overscroll 回弹中途定住 —— 夹回界内后两面板右缘仍对齐同一 tick（不留错位）")
    func settleDuringBounceKeepsPanelsTimeAligned() {
        let (e, fakes) = TrainingEnginePanLinkageTests.makeEngine(count: 200, tick: 150)
        let bounds = TrainingEnginePanLinkageTests.bounds
        e.toggleDrawingMode()

        // 拖到**超过 maxOffset**（最老边橡皮筋）再松手 → 走 bounce 分支（allowOverscroll）
        let ob = RenderStateBuilder.offsetBounds(engine: e, panel: .upper, bounds: bounds)
        #expect(ob.maxOffset > 0)                                    // 前置：真有滚动空间
        e.beginPan(panel: .upper)
        e.applyPanOffset(deltaPixels: ob.maxOffset + 400, renderBounds: bounds, panel: .upper)
        e.endPan(velocity: 0, renderBounds: bounds, panel: .upper)
        _ = fakes().last?.fire(1.0 / 60.0)
        #expect(e.upperPanel.offset > ob.maxOffset)                  // 前置：确实还在越界区（否则测不到 clamp）

        e.settleDeceleration(initiatedBy: .upper)

        // ⭐夹回界内 + 两面板右缘仍指向同一个 global tick
        #expect(e.upperPanel.offset <= ob.maxOffset)
        let m3 = e.allCandles[.m3] ?? []
        guard let upperCov = PanLinkage.rightEdgeCoverageEnd(
                  offset: e.upperPanel.offset,
                  candles: e.allCandles[e.upperPanel.period] ?? [],
                  m3: m3,
                  rawVisible: e.upperPanel.visibleCount,
                  bounds: bounds, tick: e.tick.globalTickIndex),
              let lowerCov = PanLinkage.rightEdgeCoverageEnd(
                  offset: e.lowerPanel.offset,
                  candles: e.allCandles[e.lowerPanel.period] ?? [],
                  m3: m3,
                  rawVisible: e.lowerPanel.visibleCount,
                  bounds: bounds, tick: e.tick.globalTickIndex) else {
            Issue.record("expected non-nil coverageEnd")
            return
        }
        #expect(upperCov == lowerCov)                                // ⭐无错位（补 propagate 之前这里会不等）
    }

    @Test("1a-iv：拖到越界时两指接管（先 cancelPan 再 pinch.began）—— 夹回后两面板右缘仍对齐同一 tick")
    func twoFingerTakeoverDuringOverscrollKeepsPanelsTimeAligned() {
        let (e, _) = TrainingEnginePanLinkageTests.makeEngine(count: 200, tick: 150)
        let bounds = TrainingEnginePanLinkageTests.bounds
        e.toggleDrawingMode()
        let ob = RenderStateBuilder.offsetBounds(engine: e, panel: .upper, bounds: bounds)
        #expect(ob.maxOffset > 0)                                    // 前置：真有滚动空间

        e.beginPan(panel: .upper)
        e.applyPanOffset(deltaPixels: ob.maxOffset + 400, renderBounds: bounds, panel: .upper)
        #expect(e.upperPanel.offset > ob.maxOffset)                  // 前置：确实拖进了越界区

        // 真实 UIKit 时序：两指落下 → arbiter supersede 单指 → onPan(.cancelled) → cancelPan → 然后 pinch.began
        e.cancelPan(panel: .upper)
        e.applyPinch(scale: 1.0, focusX: bounds.midX, phase: .began, panel: .upper)

        #expect(e.upperPanel.offset <= ob.maxOffset)                 // 夹回界内
        let m3 = e.allCandles[.m3] ?? []
        guard let upperCov = PanLinkage.rightEdgeCoverageEnd(
                  offset: e.upperPanel.offset,
                  candles: e.allCandles[e.upperPanel.period] ?? [],
                  m3: m3,
                  rawVisible: e.upperPanel.visibleCount,
                  bounds: bounds, tick: e.tick.globalTickIndex),
              let lowerCov = PanLinkage.rightEdgeCoverageEnd(
                  offset: e.lowerPanel.offset,
                  candles: e.allCandles[e.lowerPanel.period] ?? [],
                  m3: m3,
                  rawVisible: e.lowerPanel.visibleCount,
                  bounds: bounds, tick: e.tick.globalTickIndex) else {
            Issue.record("expected non-nil coverageEnd")
            return
        }
        #expect(upperCov == lowerCov)                                // ⭐无错位（补 propagate 之前这里会不等）
    }

    // MARK: whole-branch codex R1-high 回归：退出画线会话必须停两面板惯性
    // Task 1 让 `.drawing` 的 `panEnded` 会起减速动画（改造前 `.drawing` 吞 panEnded、不起减速，这条路不存在）。
    // 但 `endDrawingSessionIfActive` / `cancelDrawingAllPanels` 两个 teardown 只 deactivate + cancelUnchecked +
    // 补跑一次性 normalize——不停 animator。于是：画线中甩一下起惯性 → 退出画线（回 autoTracking）→ animator
    // 仍在跑 → 后续减速帧继续 `.offsetApplied` 且被 autoTracking 接受、经 propagateLinkage 连带另一面板一起漂。

    @Test("whole-branch codex R1-high 回归：toggleDrawingMode 关闭画线会话必须停两面板惯性（否则退出后画面继续漂）")
    func toggleDrawingModeOffStopsInertiaOnBothPanels() {
        let (e, fakes) = TrainingEnginePanLinkageTests.makeEngine(count: 200, tick: 150)
        let bounds = TrainingEnginePanLinkageTests.bounds       // 800×600，makeEngine 已 recordRenderBounds
        e.toggleDrawingMode()
        #expect(e.isDrawingActive(on: .upper))                 // 前置：真在画线态

        e.beginPan(panel: .upper)
        e.applyPanOffset(deltaPixels: 200, renderBounds: bounds, panel: .upper)
        e.endPan(velocity: 3000, renderBounds: bounds, panel: .upper)   // 大速度 → 起惯性
        _ = fakes().last?.fire(1.0 / 60.0)
        let mid = e.upperPanel.offset
        _ = fakes().last?.fire(1.0 / 60.0)
        #expect(e.upperPanel.offset != mid)                    // 防假绿：惯性确实在跑（否则本测试测的是空气）

        e.toggleDrawingMode()                                  // 退出画线（关闭会话）

        let after = e.upperPanel.offset
        let afterLower = e.lowerPanel.offset
        for _ in 0..<10 { _ = fakes().last?.fire(1.0 / 60.0) }
        #expect(e.upperPanel.offset == after)                  // ⭐核心：退出画线后惯性已停，offset 不再变
        #expect(e.lowerPanel.offset == afterLower)             // ⭐follower 也不再被残留惯性经联动带着漂
    }

    @Test("whole-branch codex R1-high 回归：cancelDrawingAllPanels 必须停两面板惯性（否则退出后画面继续漂）")
    func cancelDrawingAllPanelsStopsInertiaOnBothPanels() {
        let (e, fakes) = TrainingEnginePanLinkageTests.makeEngine(count: 200, tick: 150)
        let bounds = TrainingEnginePanLinkageTests.bounds
        e.toggleDrawingMode()
        #expect(e.isDrawingActive(on: .upper))                 // 前置：真在画线态

        e.beginPan(panel: .upper)
        e.applyPanOffset(deltaPixels: 200, renderBounds: bounds, panel: .upper)
        e.endPan(velocity: 3000, renderBounds: bounds, panel: .upper)   // 大速度 → 起惯性
        _ = fakes().last?.fire(1.0 / 60.0)
        let mid = e.upperPanel.offset
        _ = fakes().last?.fire(1.0 / 60.0)
        #expect(e.upperPanel.offset != mid)                    // 防假绿：惯性确实在跑

        e.cancelDrawingAllPanels()                             // 退出画线（取消整场会话）

        let after = e.upperPanel.offset
        let afterLower = e.lowerPanel.offset
        for _ in 0..<10 { _ = fakes().last?.fire(1.0 / 60.0) }
        #expect(e.upperPanel.offset == after)                  // ⭐核心：退出画线后惯性已停，offset 不再变
        #expect(e.lowerPanel.offset == afterLower)             // ⭐follower 也不再被残留惯性经联动带着漂
    }

    // 注：本 bug 的第三条退出路径 `holdOrObserve` 未加回归测试——它经 `advanceAndAccount` 调用，
    // 而 `advanceAndAccount` 自己在最开头就调了 `stopAllDeceleration()`（D7：立即中断 free-scrolling 惯性），
    // **早于**其内部对 `endDrawingSessionIfActive()` 的调用。故 animator 在 teardown 方法运行前已被这条
    // 独立的既有路径停掉，无法在这条路径上复现本 bug（已用同形状探针实测确认：修复前即为绿，不是有效回归锁）。
    // `buy`/`sell` 同样经 `advanceAndAccount`，同一原因不受本 bug 影响。真正受影响的只有 teardown 被
    // **直接**调用、不经 `advanceAndAccount` 的路径——即上面两条：`toggleDrawingMode`(关) 与 `cancelDrawingAllPanels`。

    @Test("drawingsRevision: appendDrawing 成功严格 +1，appendReviewDrawing 不动它")
    @MainActor func drawingsRevisionCoversDrawingsNotReview() throws {
        let engine = TrainingEngine.preview()          // 既有测试工厂（同文件其它测试在用）
        #expect(engine.drawingsRevision == 0)
        #expect(engine.appendDrawing(makeHLine(id: "d1", candleIndex: 3, price: 10)) == true)
        #expect(engine.drawingsRevision == 1)                 // 严格 +1
        // review 侧不动 drawingsRevision（D56）
        #expect(engine.appendReviewDrawing(makeHLine(id: "r1", candleIndex: 4, price: 11)) == true)
        #expect(engine.drawingsRevision == 1)                 // 仍是 1
    }

    @Test("drawingsRevision: deleteDrawing(at:) 严格 +1")
    @MainActor func drawingsRevisionOnDelete() throws {
        let engine = TrainingEngine.preview()
        _ = engine.appendDrawing(makeHLine(id: "d1", candleIndex: 3, price: 10))
        let before = engine.drawingsRevision
        engine.deleteDrawing(at: 0)
        #expect(engine.drawingsRevision == before + 1)
    }

    // MARK: Task 5（D67 + D66 append 部分）：append 家族信任边界

    @Test("N23b: appendDrawing/appendReviewDrawing 拒 .segment（引擎层，direct-call），不动 revision")
    @MainActor func appendRejectsSegment() {
        let engine = TrainingEngine.preview()
        let seg = DrawingObject(id: "s", toolType: .horizontal,
                                anchors: [DrawingAnchor(period: .daily, candleIndex: 3, price: 10)],
                                isExtended: false, panelPosition: 0, period: .daily, lineSubType: .segment)
        let before = engine.drawingsRevision
        #expect(engine.appendDrawing(seg) == false)          // .segment 恒不可渲染 → 拒
        #expect(engine.drawings.isEmpty)
        #expect(engine.drawingsRevision == before)           // 拒绝不动 revision
        #expect(engine.appendReviewDrawing(seg) == false)
        #expect(engine.reviewDrawings.isEmpty)
    }

    @Test("N23b2: 横规则限横工具——水平 .segment 仍拒，但非水平（.trend）.segment 合法被接收（codex WB re-attest R1）")
    @MainActor func nonHorizontalSegmentAccepted() {
        let engine = TrainingEngine.preview()
        // 对照：水平线 .segment 恒不可渲染 → 仍拒（限定后行为不变，防「blanket 放开」回归）
        let hSeg = DrawingObject(id: "h", toolType: .horizontal,
                                 anchors: [DrawingAnchor(period: .daily, candleIndex: 3, price: 10)],
                                 isExtended: false, panelPosition: 0, period: .daily, lineSubType: .segment)
        #expect(engine.appendDrawing(hSeg) == false)
        // 非水平工具（.trend）的 .segment：横规则不适用 → 接收（此前被共享引擎门静默拒→丢线）
        let tSeg = DrawingObject(id: "t", toolType: .trend,
                                 anchors: [DrawingAnchor(period: .daily, candleIndex: 3, price: 10)],
                                 isExtended: false, panelPosition: 0, period: .daily, lineSubType: .segment)
        let before = engine.drawingsRevision
        #expect(engine.appendDrawing(tSeg) == true)
        #expect(engine.drawings.contains { $0.id == "t" })
        #expect(engine.drawingsRevision == before + 1)   // 接收 → revision +1（非拒绝）
        // review 侧同一判据
        let trSeg = DrawingObject(id: "tr", toolType: .trend,
                                  anchors: [DrawingAnchor(period: .daily, candleIndex: 4, price: 11)],
                                  isExtended: false, panelPosition: 0, period: .daily, lineSubType: .segment)
        #expect(engine.appendReviewDrawing(trSeg) == true)
        #expect(engine.reviewDrawings.contains { $0.id == "tr" })
    }

    @Test("N23d: appendDrawing/appendReviewDrawing 拒空 id / 重复 id，拒绝不动 revision（D66 append 部分，codex plan-R5-F1）")
    @MainActor func appendRejectsEmptyAndDuplicateId() {
        let engine = TrainingEngine.preview()
        // 空 id → 拒
        let empty = makeHLine(id: "", candleIndex: 3, price: 10)
        #expect(engine.appendDrawing(empty) == false)
        #expect(engine.drawings.isEmpty)
        #expect(engine.drawingsRevision == 0)
        // 正常一条
        #expect(engine.appendDrawing(makeHLine(id: "A", candleIndex: 3, price: 10)) == true)
        let after1 = engine.drawingsRevision
        // 重复 id → 拒、不动 revision
        #expect(engine.appendDrawing(makeHLine(id: "A", candleIndex: 4, price: 11)) == false)
        #expect(engine.drawings.count == 1)
        #expect(engine.drawingsRevision == after1)
        // D16：review 侧拒与 original drawings 重名的 id；未冲突的 id 允许并彼此独立去重
        #expect(engine.appendReviewDrawing(makeHLine(id: "A", candleIndex: 5, price: 12)) == false)
        #expect(engine.reviewDrawings.isEmpty)
        #expect(engine.appendReviewDrawing(makeHLine(id: "REV-A", candleIndex: 5, price: 12)) == true)
        #expect(engine.appendReviewDrawing(makeHLine(id: "REV-A", candleIndex: 6, price: 13)) == false)
        #expect(engine.reviewDrawings.count == 1)
    }

    @Test("N23a: append 家族非 public + 唯一调用点（源码守卫，调用图 D67，codex plan-R5-F2；切片2 换空白无关扫描）")
    func appendFamilyTrustBoundary() throws {
        // (1) 访问级别：7 个写入面全非 public（编辑 5 + 装载 2）
        for decl in ["appendDrawing(", "appendReviewDrawing(", "routeDrawingCommit(", "deleteDrawing(at index:",
                     "removeReviewDrawing(at index:", "setReviewLossy(", "setReviewDrawings("] {
            try expectEngineInternalOnly(decl)      // 非 public **且非 package/open**（codex plan-R8-F1）
        }
        // (2) 唯一调用点（**核心**：仅非 public 不够——包内新调用者仍能绕过 handleDrawingTap 的 geometry 门）
        let appends = try callSiteCount("appendDrawing(")
        #expect(appends.map(\.count).reduce(0, +) == 1)
        #expect(appends.allSatisfy { $0.file.hasSuffix("/TrainingEngine/TrainingEngine.swift") })    // = routeDrawingCommit 内
        let reviewAppends = try callSiteCount("appendReviewDrawing(")
        #expect(reviewAppends.map(\.count).reduce(0, +) == 1)
        let route = try callSiteCount("routeDrawingCommit(")
        #expect(route.map(\.count).reduce(0, +) == 1)
        #expect(route.allSatisfy { $0.file.hasSuffix("/Drawing/DrawingEditRouter.swift") })        // 在 handleDrawingTap 的门之后
        // index 版删除：零生产调用点（D51/D67）
        #expect(try callSiteCount("deleteDrawing(at:").isEmpty)
        #expect(try callSiteCount("removeReviewDrawing(at:").isEmpty)
        // 装载入口：setReviewLossy 只在 Coordinator（复盘装载）与 TrainingEngine（setReviewDrawings 委托）
        let reviewLossy = try callSiteCount("setReviewLossy(")
        #expect(!reviewLossy.isEmpty)
        #expect(reviewLossy.allSatisfy {
            $0.file.hasSuffix("/TrainingEngine/TrainingSessionCoordinator+Review.swift") || $0.file.hasSuffix("/TrainingEngine/TrainingEngine.swift")
        })
        // setReviewDrawings 零 Sources/ 调用点（其定义委托 setReviewLossy；定义本身按 "func"+pattern 扣掉）
        #expect(try callSiteCount("setReviewDrawings(").isEmpty)
        // (3) **标识符文件作用域**（codex plan-R6-F1）：只数调用 pattern 对 append 家族同样不够——
        //     `let f = engine.appendDrawing` / `engine.routeDrawingCommit` 这类**方法引用**能把调用挪到别处，
        //     绕过「唯一调用点在 handleDrawingTap 的 :303 visibleGeometry 门之后」这条**唯一**的几何保证。
        //     update/delete 已按标识符钉死（N15/N19a），append 家族必须同判据（不留强弱两档）。
        //     ⚠️ 白名单是对 `f3f67da` 源码**实测**的（`grep -rln` + 逐条确认是代码还是注释），不是推断：
        //       `appendDrawing`/`appendReviewDrawing` 仅 TrainingEngine.swift 有代码；
        //       `routeDrawingCommit` 在 TrainingEngine.swift（定义）与 ChartContainerView.swift:304（唯一路由）；
        //       其余文件（TrainingView/DrawingSession/LossyDrawingArray）里的同名字样**全是注释**，
        //       扫描器剥注释后不计入 —— 这条正是「必须剥注释」的实证理由，别把剥注释那步删了。
        //     自动选中 PR（D85）后：`routeDrawingCommit` 的唯一调用点从 ChartContainerView.swift
        //       搬进了 DrawingEditRouter.swift；白名单同步为 TrainingEngine.swift ∪ DrawingEditRouter.swift。
        #expect(try filesMentioning("appendDrawing").allSatisfy { $0.hasSuffix("/TrainingEngine/TrainingEngine.swift") })
        #expect(try filesMentioning("appendReviewDrawing").allSatisfy { $0.hasSuffix("/TrainingEngine/TrainingEngine.swift") })
        #expect(try filesMentioning("routeDrawingCommit").allSatisfy {
            $0.hasSuffix("/TrainingEngine/TrainingEngine.swift") || $0.hasSuffix("/Drawing/DrawingEditRouter.swift")
        })
    }

    // MARK: 切片2 Task 3（D50/D58 引擎支/D62/D66）：updateDrawingStyle

    private func styleFixture(_ sub: LineSubType = .straight, _ ls: LineStyle = .solid, _ th: Int = 1,
                              _ c: DrawingColorToken = .orange, _ lm: LabelMode = .hidden) -> DrawingDefaultStyle {
        var s = DrawingDefaultStyle()
        s.lineSubType = sub; s.lineStyle = ls; s.thickness = th; s.colorToken = c; s.labelMode = lm
        return s
    }

    @Test("N2: updateDrawingStyle 只动 5 样式字段 + 两个派生，其余逐字段不变；revision +1")
    @MainActor func updateTouchesOnlyStyleFields() throws {
        let e = TrainingEngine.preview()
        let old = makeStyledHLine(id: "A", thickness: 1, text: "note", fontSize: 21)
        #expect(e.appendDrawing(old) == true)
        let rev = e.drawingsRevision
        #expect(e.updateDrawingStyle(id: "A", style: styleFixture(.straight, .dash1, 4, .green, .right)) == true)
        let now = try #require(e.drawings.first { $0.id == "A" })
        #expect(e.drawingsRevision == rev + 1)
        // 变的
        #expect(now.lineStyle == .dash1); #expect(now.thickness == 4)
        #expect(now.colorToken == .green); #expect(now.labelMode == .right)
        // 不变的（逐字段）
        #expect(now.id == old.id); #expect(now.anchors == old.anchors); #expect(now.period == old.period)
        #expect(now.panelPosition == old.panelPosition); #expect(now.revealTick == old.revealTick)
        #expect(now.locked == old.locked); #expect(now.text == old.text); #expect(now.fontSize == old.fontSize)
        #expect(now.textForm == old.textForm); #expect(now.tailAnchor == old.tailAnchor)
    }

    @Test("N3: updateDrawingStyle 对不存在 id → false、drawings 逐字段不变、revision 不递增")
    @MainActor func updateUnknownIdIsNoop() throws {
        let e = TrainingEngine.preview()
        #expect(e.appendDrawing(makeStyledHLine(id: "A")) == true)
        let before = e.drawings
        let rev = e.drawingsRevision
        #expect(e.updateDrawingStyle(id: "ZZZ", style: styleFixture(.straight, .dash1, 4)) == false)
        expectDrawingsUnchanged(e, before, revisionBefore: rev)
    }

    @Test("N12a: 引擎层恒开门——水平线改 .segment 被拒，该线逐字段不变、revision 不递增")
    @MainActor func updateRejectsUnrenderableSubType() throws {
        let e = TrainingEngine.preview()
        #expect(e.appendDrawing(makeStyledHLine(id: "A", lineSubType: .straight)) == true)
        let before = e.drawings
        let rev = e.drawingsRevision
        #expect(e.updateDrawingStyle(id: "A", style: styleFixture(.segment)) == false)
        expectDrawingsUnchanged(e, before, revisionBefore: rev)
    }

    @Test("N5 行为 + N12d: 直调（绕开面板）传未归一化的 (ray,.left) → 结果 .hidden、isExtended 派生成立")
    @MainActor func updateNormalizesAndDerivesAtWriteBoundary() throws {
        let e = TrainingEngine.preview()
        #expect(e.appendDrawing(makeStyledHLine(id: "A", lineSubType: .straight, labelMode: .left)) == true)
        #expect(e.updateDrawingStyle(id: "A", style: styleFixture(.ray, .solid, 1, .orange, .left)) == true)
        let now = try #require(e.drawings.first { $0.id == "A" })
        #expect(now.labelMode == .hidden)                    // (ray,.left) 不可表达
        #expect(now.isExtended == true)                      // 派生①
        // 改回 .straight → isExtended 回 false
        #expect(e.updateDrawingStyle(id: "A", style: styleFixture(.straight)) == true)
        #expect(e.drawings.first { $0.id == "A" }?.isExtended == false)
    }

    @Test("N21c(update): id 匹配 ≥2 条 → fail，不改任何一条、revision 不递增（D66，绝不打第一条）")
    @MainActor func updateFailsOnAmbiguousId() throws {
        let e = TrainingEngine.preview()
        #expect(e.appendDrawing(makeStyledHLine(id: "A", thickness: 1)) == true)
        // 绕过 append 的唯一性门，直接注入第二条同 id（模拟坏状态）
        e.injectDrawingsForTesting(e.drawings + [makeStyledHLine(id: "A", thickness: 2, candleIndex: 4)])
        let before = e.drawings
        let rev = e.drawingsRevision
        #expect(e.updateDrawingStyle(id: "A", style: styleFixture(.straight, .dash1, 5)) == false)
        expectDrawingsUnchanged(e, before, revisionBefore: rev)
    }

    @Test("D66: 空 id 恒 fail（写入边界不变量：id 非空）")
    @MainActor func updateRejectsEmptyId() throws {
        let e = TrainingEngine.preview()
        // fix round 1（Important 1）：夹具里若只有 id "A"，查 id "" 必然 matches.count==0，
        // 被下一道唯一性门挡下——测试通过与否跟 `guard !id.isEmpty` 这半截无关（恒真）。
        // 生产入口造不出 id=="" 的线，但 `Models.swift` 解码是 `decodeIfPresent(...) ?? ""`，
        // 缺 id 就得到空串——真实存在这类坏数据，故用 DEBUG hook 直接注入一条 id=="" 的线，
        // 使「没有这道门」时 matches.count==1 会真的走到底、真的改写它。
        e.injectDrawingsForTesting([makeStyledHLine(id: "")])   // 生产入口造不出，正是 hook 的用途
        let before = e.drawings
        let rev = e.drawingsRevision
        #expect(e.updateDrawingStyle(id: "", style: styleFixture(.straight, .dash1)) == false)
        expectDrawingsUnchanged(e, before, revisionBefore: rev)
    }

    @Test("P5/D5: 复盘模式下 updateDrawingStyle 拒绝 original drawings，允许 reviewDrawings 且不碰原线")
    @MainActor func updateRefusedForOriginalAllowedForReviewInReviewMode() throws {
        let e = TrainingEngine.preview(mode: .review)
        #expect(e.appendDrawing(makeStyledHLine(id: "A", thickness: 1)) == true)   // original 归档线
        let before = e.drawings
        let rev = e.drawingsRevision
        #expect(e.updateDrawingStyle(id: "A", style: styleFixture(.straight, .dash1, 5)) == false)
        expectDrawingsUnchanged(e, before, revisionBefore: rev)
        #expect(e.appendReviewDrawing(makeStyledHLine(id: "R1", thickness: 1)) == true)
        #expect(e.updateDrawingStyle(id: "R1", style: styleFixture(.straight, .dash1, 5)) == true)
        #expect(e.reviewDrawings.first(where: { $0.id == "R1" })?.thickness == 5)
        expectDrawingsUnchanged(e, before, revisionBefore: rev)
    }

    // MARK: 源码守卫扫描器 —— **Task 2 已建**（`Tests/.../SourceGuardScanner.swift` 的顶层函数），本文件直接调用：
    //   `squeeze` / `squeezedText` / `scanCode` / `consumeStringLiteral` / `squeezedSource` /
    //   `callCount(inSqueezed:pattern:)` / `callSiteCount(_:)` / `squeezedContains(_:_:)` /
    //   `filesMentioning(_:)` / `expectEngineInternalOnly(_:)`（同 test module 顶层函数，无需再声明）。
    //   ⚠️ **不得**在本文件另写一份扫描逻辑——同族判据留两档正是本计划一路在修的毛病。

    @Test("N15: updateDrawingStyle 非 public + Sources/ 中恰好 1 处调用（PR-4 已接线，路由在调用前先验几何）")
    func updateDrawingStyleTrustBoundary() throws {
        try expectEngineInternalOnly("updateDrawingStyle(id:")   // 存在 + 非 public/package/open（D62）
        // PR-4 已接线：`Sources/` 里**恰好 1 处**调用，且必须在那条已先验几何的 UI 编辑路由里。
        let sites = try callSiteCount("updateDrawingStyle(")
        #expect(sites.count == 1, "updateDrawingStyle 的调用文件数应为 1，实际：\(sites)")
        #expect(sites.first?.count == 1, "同一文件内也只许 1 处，实际：\(sites)")
        #expect(sites.first?.file.hasSuffix("/Drawing/DrawingEditRouter.swift") == true,
                "唯一调用点必须是 UI 编辑路由，实际：\(sites)")
        // 那条路由必须**在调用之前**先验几何（D58 候选预检 + D65 当前门）——只钉"调用点唯一"不够，
        // 唯一的那处若不验几何，几何完整性同样失守。
        let router = contractsDirForGuards
            .appendingPathComponent("Sources/KlineTrainerContracts/Drawing/DrawingEditRouter.swift").path
        #expect(try squeezedContains(router, "isDrawingVisible("),
                "路由里没有通用几何判据 isDrawingVisible —— D58/D65 的门不存在")
        let code = try squeezedSource(router)
        let geoIdx = try #require(code.range(of: squeeze("isDrawingVisible("))).lowerBound
        let callIdx = try #require(code.range(of: squeeze("engine.updateDrawingStyle("))).lowerBound
        #expect(geoIdx < callIdx, "几何判据必须排在 updateDrawingStyle 调用之前")
        // **更强的一层（codex plan-R5-F1）**：连**方法引用**（`let f = engine.updateDrawingStyle`）都要挡——
        // 那种写法源码里不出现 `updateDrawingStyle(`，只数调用 pattern 会放过它，而几何门**只**靠
        // 「唯一调用点在已验几何的 UI 路由」这条守卫成立。故按**标识符的文件作用域**钉：
        // 本切片只许出现在引擎自身文件 + 路由文件。
        let mentions = try filesMentioning("updateDrawingStyle")
        // 自足断言：`mentions` 若为空数组，下面 `allSatisfy` 恒真通过——扫描器坏掉/扫描根为空也测不出来。
        // 先钉「确实扫到了东西」（今天必非空：至少引擎自身这一处），再判"扫到的都在白名单里"。
        #expect(!mentions.isEmpty, "扫描器返回空——`updateDrawingStyle` 连引擎自身都没扫到，守卫已失效")
        // fix round 1（Minor 2）：`.contains("TrainingEngine.swift")` 是路径子串匹配——任何叫
        // `XxxTrainingEngine.swift` 的文件都会被误判进白名单，绕过守卫。改成精确尾匹配
        // （目录 + 文件名都钉死），才真的只放行引擎自身这一个文件。
        #expect(mentions.allSatisfy {
            $0.hasSuffix("/TrainingEngine/TrainingEngine.swift")
                || $0.hasSuffix("/Drawing/DrawingEditRouter.swift")
        }, "updateDrawingStyle 被引擎与唯一路由以外的文件提到（含方法引用）：\(mentions)")
        // PR-4：白名单文件**内部**的方法 vend（`{ updateDrawingStyle }`）能绕过上面两层
        // （不出现调用 pattern + 文件本身在白名单里）→ 第三层按「裸标识符」钉死。
        try expectIdentifierNeverVended("updateDrawingStyle", inFiles: mentions)
    }

    // MARK: 1b-ii PR-1 Task 4（D71）：setDrawingLocked 信任边界三层守卫 + locked/drawings 写入面守卫

    @Test("L11: setDrawingLocked 非 public + Sources/ 中恰好 1 处调用（路由在调用前先验几何）")
    @MainActor func setDrawingLockedTrustBoundary() throws {
        // 第一层：存在 + 非 public/package/open（含 public extension，D69 约束 3）
        try expectEngineInternalOnly("setDrawingLocked(id:")

        // 第二层：`Sources/` 里恰好 1 处调用，且在那条已先验几何的 UI 路由里
        let sites = try callSiteCount("setDrawingLocked(")
        #expect(sites.count == 1, "setDrawingLocked 的调用文件数应为 1，实际：\(sites)")
        #expect(sites.first?.count == 1, "同一文件内也只许 1 处，实际：\(sites)")
        #expect(sites.first?.file.hasSuffix("/Drawing/DrawingEditRouter.swift") == true,
                "唯一调用点必须是 UI 编辑路由，实际：\(sites)")

        // ⚠️ 整支终审③：这条只证「几何判据的字面文本排在调用字面之前」——`code.range(of:)` 取的是**首次**
        //    出现，而 `HorizontalLineTool.visibleGeometry(` 首次出现在文件最前面的 `selectionGeometryVisible`
        //    里，与 `toggleLockSelected` 自己有没有验几何**无关**（删掉 `toggleLockSelected` 里的
        //    `guard canToggleLock(engine: engine)` 这条断言照样绿）。它对「文件里存在几何判据」这件事
        //    仍有意义，故保留；但「唯一那处若不验几何同样失守」这句不准——那道更强的保证由下面
        //    `toggleLockRouteRecomputesGeometryItself` 承担（逐字断言 `guard canToggleLock(engine: engine)`
        //    确实出现在 `toggleLockSelected` 体内）。
        let router = contractsDirForGuards
            .appendingPathComponent("Sources/KlineTrainerContracts/Drawing/DrawingEditRouter.swift").path
        let code = try squeezedSource(router)
        let geoIdx = try #require(code.range(of: squeeze("isDrawingVisible("))).lowerBound
        let callIdx = try #require(code.range(of: squeeze("engine.setDrawingLocked("))).lowerBound
        #expect(geoIdx < callIdx, "几何判据必须排在 setDrawingLocked 调用之前")

        // 第三层：方法引用（`let f = engine.setDrawingLocked`）不出现调用 pattern，只数调用会放过它
        let mentions = try filesMentioning("setDrawingLocked")
        #expect(!mentions.isEmpty, "扫描器返回空 —— 守卫已失效")
        #expect(mentions.allSatisfy {
            $0.hasSuffix("/TrainingEngine/TrainingEngine.swift")
                || $0.hasSuffix("/Drawing/DrawingEditRouter.swift")
        }, "setDrawingLocked 被引擎与唯一路由以外的文件提到（含方法引用）：\(mentions)")
        try expectIdentifierNeverVended("setDrawingLocked", inFiles: mentions)
    }

    /// N-B 第 1 条（spec §1.6）：`TrainingEngine.swift` 里**语义性** locked 写入恰好 1 处。
    /// 拷贝直传（`locked: locked` / `old.locked` / `d.locked` / `drawing.locked`）不算。
    @Test("L12: TrainingEngine 里非拷贝直传的 locked 写入恰好 1 处（在 setDrawingLocked 里）")
    @MainActor func semanticLockedWriteIsSingleSite() throws {
        let code = try squeezedSource(trainingEnginePath)
        let total = code.components(separatedBy: "locked:").count - 1
        var passthrough = 0
        for form in ["locked:locked", "locked:old.locked", "locked:d.locked", "locked:drawing.locked"] {
            passthrough += code.components(separatedBy: form).count - 1
        }
        #expect(total - passthrough == 1,
                "语义性 locked 写入应恰好 1 处，实际 total=\(total) passthrough=\(passthrough)")
        #expect(code.contains(squeeze("locked: newLocked")),
                "那一处必须是 setDrawingLocked 里的 `locked: newLocked`（见 Global Constraint #1）")
    }

    /// N-B 第 2 条（spec §1.6）—— **不可省，与 L12 是两条不同的判据**（codex P-R1-F1）。
    /// L12 只数 `locked:` 字样；而**整对象赋值** `drawings[i] = <locked 不同的对象>` 字面上**不含**
    /// `locked:`，会从 L12 底下整个溜过去 —— 它恰恰是绕过路由/几何/唯一性信任边界的第二条路。
    /// 故本条按**结构性写入点**穷尽计数。
    ///
    /// ⚠️ 必须排除 `reviewDrawings`：它以**子串**形式包含 `drawings`，朴素计数会把复盘侧写入
    ///    算进来（假阳性）；而为了迁就它去放宽判据，又会让真正的新写入面溜过去。
    ///    故判据 = 「`drawings` 紧邻的前一个字符不是标识符字符」，与 `bareIdentifierReferences` 同款边界法。
    @Test("L12b: TrainingEngine 里 drawings 的结构性写入点恰好 16 处（穷尽性，多一处即红）")
    @MainActor func engineDrawingsWriteSurfaceIsExhaustive() throws {
        let code = try squeezedSource(trainingEnginePath)
        let n = engineDrawingsStructuralWrites(code)
        // PR-2（1b-ii 撤销 Task 3，applyUndoEntry 落地）后的构成（每一处都必须能对上号）：
        //   drawings.remove(at:) ×2  → deleteDrawing(at:) / deleteDrawing(id:)
        //   drawings.append(     ×1  → appendDrawing
        //   drawings[x] =        ×2  → updateDrawingStyle / setDrawingLocked
        //   drawings.remove(at:) ×1  → applyUndoEntry（undo 画线 / redo 删线共用这一行）
        //   drawings.insert(     ×1  → applyUndoEntry（undo 删线 / redo 画线共用这一行）
        //   drawings[x] =        ×1  → applyUndoEntry（undo/redo 改样式与锁定共用这一行）
        // ⚠️ 原注释曾预告"届时改为 6"——那是只数了 `insert(` 那一处的低估；D76 明令 applyUndoEntry
        //    不得复用四个写入 API，必然要**新增三处**自己的 remove/insert/subscript-assign，
        //    而不是复用已有的 5 处。实测 n=8 与三处新增逐一对得上号，故改基线为 8（非判据放宽）。
        // ⚠️ 整支终审②（Important-4）：判据补上**整体赋值** `drawings = <表达式>` 后，8 → 10——
        //    新数到的两处**不是**放宽判据，是原判据的头注本就声称「穷尽全部会打乱数组内容/顺序的
        //    方法」却漏了最彻底的那一种：
        //   self.drawings = seededLossy.drawings ×1  → init（resume 场景重新种子）
        //   drawings = ds                         ×1  → injectDrawingsForTesting（测试专用换血口，
        //                                                会让栈里已存的下标必然错位，故它同时是 U-N3a 的靶子）
        //    **不是**「整体赋值不计入」——那句旧注释本身就是本次要修的缺陷，别再抄。
        // ⚠️ P1c 第 3 片（D136）：10 → 11 —— 新增 `updateDrawingAnchor` 里 `drawings[i] = updated` 那一处
        //    结构性写入；P1c 第 6 片（N7/N8）：11 → 12 —— 新增 `removeDrawingAnchor` 里 `drawings[i] = updated` 那一处；
        //    P2b（D180）：12 → 13 —— 新增 `updateDrawingAnchors` 里 `drawings[i] = updated` 那一处；
        //    P3（D187/D189）：13 → 16 —— 新增 `updateDrawingText` / `updateDrawingTextStyle` /
        //    `updateDrawingTextGeometry` 三处各自唯一的 `drawings[i] = updated`。
        //    本条与 `DrawingUndoSourceGuardTests.test_uG4_...` 的 `total` 断言是同一个事实的两份副本（均同步为 16）。
        #expect(n == 16, """
            drawings 结构性写入点应为 16，实际 \(n)。
            多了 = 出现了未经分类的新写入面（可能绕过路由/几何/唯一性三道门）；
            少了 = 判据坏了或某个写入面被挪走。两种都必须查清再改期望值，不许直接改数字。
            """)
    }

    // MARK: 切片2 Task 5（D51/D60/D66）：deleteDrawing(id:)

    @Test("删除成功: 按 id 移除 + revision +1")
    @MainActor func deleteByIdRemovesAndBumps() throws {
        let e = TrainingEngine.preview()
        #expect(e.appendDrawing(makeStyledHLine(id: "A")) == true)
        #expect(e.appendDrawing(makeStyledHLine(id: "B", candleIndex: 4)) == true)
        let rev = e.drawingsRevision
        #expect(e.deleteDrawing(id: "A") == true)
        #expect(e.drawings.map(\.id) == ["B"])
        #expect(e.drawingsRevision == rev + 1)
    }

    @Test("N4: deleteDrawing(id:) 对不存在 id → false、逐字段不变、revision 不递增")
    @MainActor func deleteUnknownIdIsNoop() throws {
        let e = TrainingEngine.preview()
        #expect(e.appendDrawing(makeStyledHLine(id: "A")) == true)
        let before = e.drawings
        let rev = e.drawingsRevision
        #expect(e.deleteDrawing(id: "ZZZ") == false)
        expectDrawingsUnchanged(e, before, revisionBefore: rev)
    }

    @Test("D66(delete): 空 id 恒 fail（写入边界不变量：id 非空）")
    @MainActor func deleteRejectsEmptyId() throws {
        // 同 Task 3 的 updateRejectsEmptyId 教训：若夹具里只有非空 id 的线，查 id "" 必然
        // matches.count==0，会先被唯一性门挡下——测试通过与否跟 `guard !id.isEmpty` 这半截无关（恒真）。
        // 生产入口造不出 id=="" 的线，用 DEBUG hook 直接注入一条 id=="" 的线，
        // 使「没有这道门」时 matches.count==1 会真的走到底、真的删掉它。
        let e = TrainingEngine.preview()
        e.injectDrawingsForTesting([makeStyledHLine(id: "")])   // 生产入口造不出，正是 hook 的用途
        let before = e.drawings
        let rev = e.drawingsRevision
        #expect(e.deleteDrawing(id: "") == false)
        expectDrawingsUnchanged(e, before, revisionBefore: rev)
    }

    @Test("N13b/N19b: 引擎层删除对 locked 线 fail-closed（降 internal 后引擎门仍在）")
    @MainActor func deleteRejectsLocked() throws {
        let e = TrainingEngine.preview()
        #expect(e.appendDrawing(makeStyledHLine(id: "L", locked: true)) == true)
        let before = e.drawings
        let rev = e.drawingsRevision
        #expect(e.deleteDrawing(id: "L") == false)
        expectDrawingsUnchanged(e, before, revisionBefore: rev)   // 含「仍在」+ id 未被改写
    }

    @Test("N13c 反向对照（删除侧）: 同一条线未锁定时删除成功、revision +1")
    @MainActor func deleteAcceptsUnlocked() throws {
        let e = TrainingEngine.preview()
        #expect(e.appendDrawing(makeStyledHLine(id: "U", locked: false)) == true)
        let rev = e.drawingsRevision
        #expect(e.deleteDrawing(id: "U") == true)
        #expect(e.drawings.isEmpty)
        #expect(e.drawingsRevision == rev + 1)
    }

    @Test("N21c(delete): id 匹配 ≥2 条 → fail，不删任何一条、revision 不递增")
    @MainActor func deleteFailsOnAmbiguousId() throws {
        let e = TrainingEngine.preview()
        #expect(e.appendDrawing(makeStyledHLine(id: "A")) == true)
        e.injectDrawingsForTesting(e.drawings + [makeStyledHLine(id: "A", candleIndex: 4)])
        let before = e.drawings
        let rev = e.drawingsRevision
        #expect(e.deleteDrawing(id: "A") == false)
        expectDrawingsUnchanged(e, before, revisionBefore: rev)
    }

    @Test("工具门补完（codex plan-R11-F1 + R12-F1）：未实现的已知工具线改不动样式，但**可整条删**")
    @MainActor func unimplementedToolLineIsDeletable() throws {
        let e = TrainingEngine.preview()
        let unimplemented = DrawingObject(id: "C", toolType: .ray,
                                          anchors: [DrawingAnchor(period: .daily, candleIndex: 3, price: 10)],
                                          isExtended: false, panelPosition: 0, period: .daily)
        #expect(e.appendDrawing(unimplemented) == true)
        var st = DrawingDefaultStyle(); st.thickness = 4
        #expect(e.updateDrawingStyle(id: "C", style: st) == false)   // 改不动（未实现工具门）
        let rev = e.drawingsRevision
        #expect(e.deleteDrawing(id: "C") == true)                    // 但删得掉
        #expect(e.drawings.isEmpty)
        #expect(e.drawingsRevision == rev + 1)
    }

    @Test("N14c2（codex plan-R17-F1）: 未来**字段**线也必须删得掉——否则既改不动又删不掉，这一局永久锁死")
    @MainActor func futureFieldLineCanBeDeleted() throws {
        // 未来顶层字段没有任何控件能覆盖 → 它永远改不动；删除是**唯一**保底解封手段，
        // 故 `deleteDrawing(id:)` **绝不能**检查未来数据（spec D65 的门对照表已写死）。
        let raw = #"{"id":"X","toolType":"horizontal","anchors":[{"period":"3m","candleIndex":1,"price":9.0}],"isExtended":false,"panelPosition":0,"revealTick":0,"period":"3m","futureIndependentTextColor":true}"#
        let e = makeEngineWithLossy(try lossyFromRaw(raw))
        #expect(e.loadedDrawingsLossy.hasKnownFutureFields(liveIds: ["X"]) == true)
        var st = DrawingDefaultStyle(); st.thickness = 3
        #expect(e.updateDrawingStyle(id: "X", style: st) == false)      // 改不动（没有控件能覆盖那个 key）
        let rev = e.drawingsRevision
        #expect(e.deleteDrawing(id: "X") == true)                       // 但删得掉
        #expect(e.drawings.isEmpty)
        #expect(e.drawingsRevision == rev + 1)
        let merged = try e.loadedDrawingsLossy.reconciled(currentKnown: e.drawings)
        #expect(!String(decoding: try merged.encoded(), as: UTF8.self).contains("futureIndependentTextColor"))
    }

    @Test("N14c(引擎版): 未来枚举值线**可以删**（D61 只挡改样式，不挡整条删除）")
    @MainActor func futureEnumLineCanBeDeleted() throws {
        let raw = #"{"id":"F","toolType":"horizontal","anchors":[{"period":"3m","candleIndex":1,"price":9.0}],"isExtended":false,"panelPosition":0,"revealTick":0,"period":"3m","colorToken":"futureNeon","textColorToken":"futureCyan"}"#
        let e = makeEngineWithLossy(try lossyFromRaw(raw))
        let rev = e.drawingsRevision
        #expect(e.deleteDrawing(id: "F") == true)
        #expect(e.drawings.isEmpty)
        #expect(e.drawingsRevision == rev + 1)
        // 删整条不产生"部分抹除"：reconcile 后该条整体消失（不残留半截 raw）
        let data = try e.loadedDrawingsLossy.reconciled(currentKnown: e.drawings).encoded()
        let text = String(decoding: data, as: UTF8.self)
        #expect(!text.contains("futureNeon"))
    }

    @Test("P5/D5: 复盘模式下 deleteDrawing(id:) 拒绝 original drawings，允许未锁定 reviewDrawings")
    @MainActor func deleteRefusedForOriginalAllowedForReviewInReviewMode() throws {
        let e = TrainingEngine.preview(mode: .review)
        #expect(e.appendDrawing(makeStyledHLine(id: "A")) == true)
        let before = e.drawings
        let rev = e.drawingsRevision
        #expect(e.deleteDrawing(id: "A") == false)
        expectDrawingsUnchanged(e, before, revisionBefore: rev)
        #expect(e.appendReviewDrawing(makeStyledHLine(id: "R1")) == true)
        #expect(e.deleteDrawing(id: "R1") == true)
        #expect(e.reviewDrawings.isEmpty)
        expectDrawingsUnchanged(e, before, revisionBefore: rev)
    }

    @Test("N19a: deleteDrawing(id:) 非 public + Sources/ 中恰好 1 处调用（PR-4 已接线，路由=唯一调用点）")
    func deleteByIdTrustBoundary() throws {
        try expectEngineInternalOnly("deleteDrawing(id:")        // 存在 + 非 public/package/open（D51）
        // PR-4 已接线：`Sources/` 里**恰好 1 处**调用，在 UI 删除路由（`deleteSelected`
        // 内部先调 `canDelete` 在确认那一刻重算几何，见本文件下方 N19e 结构守卫）。
        let idSites = try callSiteCount("deleteDrawing(id:")
        #expect(idSites.count == 1 && idSites.first?.count == 1,
                "deleteDrawing(id:) 应恰好 1 处调用，实际：\(idSites)")
        #expect(idSites.first?.file.hasSuffix("/Drawing/DrawingEditRouter.swift") == true,
                "唯一调用点必须是 UI 删除路由，实际：\(idSites)")
        // N19d 不回归：index 版本仍零调用点、仍非 public。
        let atSites = try callSiteCount("deleteDrawing(at:")
        #expect(atSites.isEmpty, "deleteDrawing(at:) 应零调用点：\(atSites)")
        try expectEngineInternalOnly("deleteDrawing(at index:")  // index 版同样不得包外可达（D51 R7 修订）
        // 标识符作用域（codex plan-R5-F1，连方法引用一起挡）：`deleteDrawing` 本切片只许出现在
        // 引擎自身文件 + `DrawingToolManager.swift`（1a-iv 交接①在案的**死代码**，spec §1.2/§8#5 明令本期不动，
        // 它有自己的同名 `deleteDrawing(at:)`，与引擎写入面无关）+ 本 PR 的删除路由文件。
        let mentions = try filesMentioning("deleteDrawing")
        // 自足断言：`mentions` 若为空数组，下面 `allSatisfy` 恒真通过——扫描器坏掉/扫描根为空也测不出来。
        // 先钉「确实扫到了东西」（今天必非空：引擎自身 + `DrawingToolManager` 两处），再判"扫到的都在白名单里"。
        #expect(!mentions.isEmpty, "扫描器返回空——`deleteDrawing` 连引擎自身都没扫到，守卫已失效")
        #expect(mentions.allSatisfy {
            $0.hasSuffix("/TrainingEngine/TrainingEngine.swift")
                || $0.hasSuffix("/Drawing/DrawingToolManager.swift")
                || $0.hasSuffix("/Drawing/DrawingEditRouter.swift")
        }, "deleteDrawing 被白名单以外的文件提到（含方法引用）：\(mentions)")
        try expectIdentifierNeverVended("deleteDrawing", inFiles: mentions)
    }

    @Test("PD2 结构守卫（codex plan-R1-F2）：两条读法不得混用 —— UI 只调 *Enabled，路由只调 can*")
    func twoGeometryReadsNeverCrossWired() throws {
        // UI 层（TrainingView / 底栏 / 面板）不得出现现算版谓词
        for rel in ["Sources/KlineTrainerContracts/UI/TrainingView.swift",
                    "Sources/KlineTrainerContracts/UI/DrawingModeBar.swift",
                    "Sources/KlineTrainerContracts/UI/DrawingStylePanel.swift",
                    "Sources/KlineTrainerContracts/UI/DrawingStyleParams.swift"] {
            let code = try squeezedSource(contractsDirForGuards.appendingPathComponent(rel).path)
            #expect(!code.contains(squeeze("DrawingEditRouter.canEditStyle(")),
                    "\(rel) 调了现算版谓词 —— SwiftUI 建立不了 observation 依赖，平移后控件不重绘")
            #expect(!code.contains(squeeze("DrawingEditRouter.canDelete(")), "\(rel) 同上")
            #expect(!code.contains(squeeze("DrawingEditRouter.canToggleLock(")), "\(rel) 同上")
        }
        // 路由内部不得读 observable 提示（陈旧值会放行真写入）。
        // ⚠️ 整支终审②：三个 can* 现算谓词**逐个按函数名切片**（不是取「第一个到最后一个」的一整段）——
        //    `canToggleLock` 定义在文件末尾，与它相邻的 `lockButtonEnabled` 是 UI 版、**必须**读 observable
        //    提示；若图省事把切片扩大到覆盖 canToggleLock 就会把 lockButtonEnabled 的合法读也扫进来，
        //    把这条守卫打成恒红。故每个 can* 只切到**紧邻它的下一个函数**为止。
        let router = try squeezedSource(contractsDirForGuards
            .appendingPathComponent("Sources/KlineTrainerContracts/Drawing/DrawingEditRouter.swift").path)
        let canPredicateSlices: [(name: String, nextMarker: String)] = [
            ("canEditStyle", "static func canDelete("),
            ("canDelete", "static func styleControlsEnabled("),
            ("canToggleLock", "static func lockButtonEnabled("),
        ]
        for (name, nextMarker) in canPredicateSlices {
            let start = try #require(router.range(of: squeeze("static func \(name)(")),
                                      "\(name) 不见了？")
            let end = try #require(router.range(of: squeeze(nextMarker)), "\(nextMarker) 不见了？")
            let liveBlock = String(router[start.lowerBound..<end.lowerBound])
            // ⚠️ **两种拼法都要禁**（整支 Opus 终审 Minor-1，已复验）：needle 只写小写 `session.` 时，
            //    `engine.drawingSession.selectionGeometryVisible`（**大写 S**，恰恰是最自然的写法）匹配不上
            //    → 守卫恒不触发。终审的变异 A 正是这么写的，本条当时**没红**，全靠 4 条行为测试拦住。
            //    源码守卫这一层比行为层弱的根因不是「读错文本来源」（PD7 已解决），而是「needle 拼法不全」。
            for needle in ["session.selectionGeometryVisible", "drawingSession.selectionGeometryVisible"] {
                #expect(!liveBlock.contains(squeeze(needle)),
                        "\(name) 里读到了 observable 提示（拼法 \(needle)）—— 确认框时间窗内会用陈旧值放行写入（N19e）")
            }
        }
        // 反向自足断言：UI 版确实读了提示（防上面两条在「谁都没调」的空状态下恒真）
        #expect(router.contains(squeeze("engine.drawingSession.selectionGeometryVisible")),
                "UI 版谓词没读 observable 提示 —— 那套信号白建了")
    }

    @Test("N19e 结构守卫：删除路由自己现算几何（不接受调用方传进来的陈旧布尔）")
    func deleteRouteRecomputesGeometryItself() throws {
        let router = contractsDirForGuards
            .appendingPathComponent("Sources/KlineTrainerContracts/Drawing/DrawingEditRouter.swift").path
        let code = try squeezedSource(router)
        // deleteSelected 体内必须调 canDelete（它内部现算 visibleGeometry），
        // 而不是收一个 `geometryVisible: Bool` 参数（那就把判定时刻交给了调用方 = 时序 bug）。
        #expect(code.contains(squeeze("static func deleteSelected(engine: TrainingEngine) -> Bool")),
                "deleteSelected 签名变了？它不得新增任何几何入参")
        #expect(code.contains(squeeze("guard canDelete(engine: engine)")),
                "deleteSelected 必须自己调 canDelete 现算几何")
    }

    /// 镜像 `deleteRouteRecomputesGeometryItself`（整支终审③）：L11 里「几何判据排在调用之前」
    /// 那条断言只看**首次出现位置**，与 `toggleLockSelected` 自己有没有验几何无关（详见 L11 处注释）——
    /// 真正能挡住「删掉 `guard canToggleLock(...)` 却不被抓到」的是这一条：直接断言 `toggleLockSelected`
    /// 体内逐字含 `guard canToggleLock(engine: engine)`，且签名不得新增几何入参。
    @Test("N19e 镜像 / D71：锁定路由自己现算几何（不接受调用方传进来的陈旧布尔）")
    func toggleLockRouteRecomputesGeometryItself() throws {
        let router = contractsDirForGuards
            .appendingPathComponent("Sources/KlineTrainerContracts/Drawing/DrawingEditRouter.swift").path
        let code = try squeezedSource(router)
        #expect(code.contains(squeeze("static func toggleLockSelected(engine: TrainingEngine) -> Bool")),
                "toggleLockSelected 签名变了？它不得新增任何几何入参")
        #expect(code.contains(squeeze("guard canToggleLock(engine: engine)")),
                "toggleLockSelected 必须自己调 canToggleLock 现算几何")
    }

    // MARK: 1b-ii PR-1 Task 1（D69）：setDrawingLocked 门列表

    /// 正向档（Global Constraint #9 要求）：健康输入**必须被放行**，且真的改了 locked。
    /// 少了这一条，一个恒 `return false` 的实现会让下面四条负向断言全绿。
    @Test("L1 正向: 训练模式 + id 唯一非空 + 未锁 → 上锁成功、locked 变 true、revision +1")
    @MainActor func setLockedHappyPath() throws {
        let e = TrainingEngine.preview()
        let d = makeHorizontalDrawing(id: "L1")
        #expect(e.appendDrawing(d))
        let rev = e.drawingsRevision
        #expect(e.setDrawingLocked(id: "L1", locked: true) == true)
        #expect(e.drawings.first(where: { $0.id == "L1" })?.locked == true)
        #expect(e.drawingsRevision == rev + 1)
    }

    /// 解锁必须走得通 —— 这是本 API 存在的全部理由（D69 门② 被刻意豁免）。
    @Test("L2 解锁: 已锁的线能解开（updateDrawingStyle 的 locked 门在此不适用）")
    @MainActor func setLockedCanUnlock() throws {
        let e = TrainingEngine.preview()
        #expect(e.appendDrawing(makeHorizontalDrawing(id: "L2")))
        #expect(e.setDrawingLocked(id: "L2", locked: true))
        let rev = e.drawingsRevision
        #expect(e.setDrawingLocked(id: "L2", locked: false) == true)
        #expect(e.drawings.first(where: { $0.id == "L2" })?.locked == false)
        #expect(e.drawingsRevision == rev + 1)
    }

    @Test("L3 门⓪(P5/D5): 复盘模式拒绝 original drawings 锁定，允许 reviewDrawings 锁定且不动 drawings")
    @MainActor func setLockedRefusedForOriginalAllowedForReviewInReview() throws {
        let e = TrainingEngine.preview(mode: .review)   // 既有形态，同 :893 / :1066
        #expect(e.appendDrawing(makeHorizontalDrawing(id: "L3")))
        let before = e.drawings
        let rev = e.drawingsRevision
        #expect(e.setDrawingLocked(id: "L3", locked: true) == false)
        expectDrawingsUnchanged(e, before, revisionBefore: rev)
        #expect(e.appendReviewDrawing(makeHorizontalDrawing(id: "RL3")))
        #expect(e.setDrawingLocked(id: "RL3", locked: true) == true)
        #expect(e.reviewDrawings.first(where: { $0.id == "RL3" })?.locked == true)
        expectDrawingsUnchanged(e, before, revisionBefore: rev)
    }

    /// fix round 1（控制者复核）：原版用 `appendDrawing(id: "L4")` 造非空 id 画线，对 `id: ""` 查询时
    /// `matches` 恒为空 —— 唯一性门（`matches.count == 1`）先把它挡掉了，删掉 `guard !id.isEmpty`
    /// 变异验证不出来（实测确认：全 5 条测试仍绿）。改用 `injectDrawingsForTesting` 塞一条 id 为空
    /// 字符串的画线（绕过 `appendDrawing` 的 D66 非空检查）：这样 `id: ""` 在 `matches` 里能找到唯一
    /// 匹配，唯一性门够不着这条路径，只剩 `guard !id.isEmpty` 能拒它 —— 判别力落在它本该守的那道门上。
    @Test("L4 门①: 空 id → false，什么都不动")
    @MainActor func setLockedRejectsEmptyID() throws {
        let e = TrainingEngine.preview()
        e.injectDrawingsForTesting([makeHorizontalDrawing(id: "")])
        let before = e.drawings
        let rev = e.drawingsRevision
        #expect(e.setDrawingLocked(id: "", locked: true) == false)
        expectDrawingsUnchanged(e, before, revisionBefore: rev)
    }

    /// 重复 id：**两条都不许被改**（不是「改第一条」）。
    @Test("L5 门①: 重复 id → false，且两条同 id 的线都没被改")
    @MainActor func setLockedRejectsDuplicateID() throws {
        let e = TrainingEngine.preview()
        e.injectDrawingsForTesting([makeHorizontalDrawing(id: "DUP"),
                                    makeHorizontalDrawing(id: "DUP", price: 11.0)])
        let before = e.drawings
        let rev = e.drawingsRevision
        #expect(e.setDrawingLocked(id: "DUP", locked: true) == false)
        #expect(e.drawings.allSatisfy { $0.locked == false })
        expectDrawingsUnchanged(e, before, revisionBefore: rev)
    }

    // MARK: 1b-ii PR-1 Task 3（D80）：四个写入 API 统一「内容未变 = 零副作用」

    @Test("L9 D80: 同样式再调 updateDrawingStyle → 返回 true 但 revision 不动、内容不变")
    @MainActor func updateStyleNoOpHasNoSideEffect() throws {
        let e = TrainingEngine.preview()
        #expect(e.appendDrawing(makeHorizontalDrawing(id: "N1")))
        var s = DrawingDefaultStyle()
        s.thickness = 3; s.colorToken = .green
        #expect(e.updateDrawingStyle(id: "N1", style: s))          // 第一次：真改动
        let before = e.drawings
        let rev = e.drawingsRevision
        #expect(e.updateDrawingStyle(id: "N1", style: s) == true)   // 第二次：同样式 no-op
        expectDrawingsUnchanged(e, before, revisionBefore: rev)
    }

    @Test("L10 D80: 已锁的线再上锁 → 返回 true 但 revision 不动")
    @MainActor func setLockedIdempotentHasNoSideEffect() throws {
        let e = TrainingEngine.preview()
        #expect(e.appendDrawing(makeHorizontalDrawing(id: "N2")))
        #expect(e.setDrawingLocked(id: "N2", locked: true))
        let before = e.drawings
        let rev = e.drawingsRevision
        #expect(e.setDrawingLocked(id: "N2", locked: true) == true)
        expectDrawingsUnchanged(e, before, revisionBefore: rev)
    }
}
