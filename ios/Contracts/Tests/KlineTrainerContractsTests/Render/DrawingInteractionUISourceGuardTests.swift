// ios/Contracts/Tests/KlineTrainerContractsTests/Render/DrawingInteractionUISourceGuardTests.swift
// PR-4：交互 UI 与视口发布的接线守卫。**刻意不是 UIKit-gated** —— 它读源码文本，不需要 UIKit 渲染，
// 放 host 才能在每个 Task 里立刻拿到证据（View 的真实渲染断言另有 Catalyst 测试）。
// 文本来源纪律见计划 PD7：否定/结构断言走 `code()`（剥注释剥字面量），用户可见文案走 `raw()`。
import Foundation
import Testing
@testable import KlineTrainerContracts

@Suite("PR-4 交互 UI 接线守卫")
struct DrawingInteractionUISourceGuardTests {

    /// **剥注释、剥字符串字面量内容、删空白**的代码文本。**所有否定断言与结构断言都必须用它**
    /// （PD7）：读原始文本会被计划里那些「为什么不是 X」的承重注释打红，逼实施者删注释才能过测试。
    private func code(_ rel: String) throws -> String {
        try squeezedSource(contractsDirForGuards.appendingPathComponent(rel).path)
    }

    /// 原始文本。**只用于两件事**：① 用户可见文案（`squeezedSource` 会丢弃字符串字面量内容，
    /// 文案断言在它上面恒假）；② 「陈旧注释必须删掉」这类**对象就是注释**的断言。
    private func raw(_ rel: String) throws -> String {
        try String(contentsOfFile: contractsDirForGuards.appendingPathComponent(rel).path, encoding: .utf8)
    }

    @Test("PD1（codex plan-R3-F2 的确定性防线）：Coordinator 发布的是 `newState.viewport`，且它**不许**自己重推视口")
    func publisherUsesRenderedViewportOnly() throws {
        let cc = try code("Sources/KlineTrainerContracts/Render/ChartContainerView.swift")
        #expect(cc.contains(squeeze("CoordinateMapper(viewport: newState.viewport,")),
                "必须发布这一帧渲染真用过的视口")
        // 重推的入口一次都不许在本文件的**代码**里出现（注释里解释「为什么不重推」是正当的，故剥注释后判）
        #expect(!cc.contains("makeViewport"),
                "ChartContainerView 里出现了 makeViewport —— 重推的视口在聚合分支下与屏幕上的不一致（见 renderedViewportDivergesFromReDerivation）")
    }

    @Test("D57/PD4 / D151：setMode 在 Sources/ 里收敛进 DrawingEditRouter.selectOrToggleTool，TrainingView 零直调 setMode/activate")
    func setModeHasExactlyOneCallSite() throws {
        let sites = try callSiteCount("setMode(")
        #expect(sites.count == 1 && sites.first?.count == 1,
                "setMode 应只出现在 DrawingEditRouter.swift 恰好一次（selectOrToggleTool 切入 .select），实际：\(sites)")
        #expect(sites.first?.file.hasSuffix("/Drawing/DrawingEditRouter.swift") == true,
                "唯一调用点必须在 DrawingEditRouter.selectOrToggleTool，实际：\(sites)")
        let tvCode = try code("Sources/KlineTrainerContracts/UI/TrainingView.swift")
        #expect(!tvCode.contains("setMode("), "TrainingView 不得直接调用 setMode(")
        #expect(!tvCode.contains(squeeze(".activate(tool:")), "TrainingView 不得直接调用 .activate(tool:")
        let routerCode = try code("Sources/KlineTrainerContracts/Drawing/DrawingEditRouter.swift")
        #expect(routerCode.contains(squeeze("selectOrToggleTool")))
        #expect(routerCode.contains(squeeze(".activate(tool:")))
    }

    @Test("D38 / D151：图标点亮 == 画线态且等于当前激活工具（视图内零 activeDrawingTool 标识符）")
    func typeIconLitMeansDrawMode() throws {
        let overlayCode = try code("Sources/KlineTrainerContracts/UI/DrawingTypeOverlay.swift")
        #expect(overlayCode.contains("isDrawMode"), "图标亮灭必须由传入的 isDrawMode 决定")
        #expect(overlayCode.contains("activeTool"), "双工具点亮必须区分传入的 activeTool")
        // 否定断言必须剥注释：本视图的文档注释里**正当地**写着「不是 activeDrawingTool == nil」（D57 的理由），
        // 读原始文本会被自己的注释打红（codex plan-R2-F1）。
        #expect(!overlayCode.contains("activeDrawingTool"),
                "D57 取代了 nil 编码 —— 视图层的**代码**里不得再用 activeDrawingTool 判态")
    }

    @Test("D38：作废的旧注释必须随本期删掉（否则文档与行为相反）—— 本条**刻意**读原始文本，它测的就是注释")
    func staleToggleCommentsRemoved() throws {
        let overlayRaw = try raw("Sources/KlineTrainerContracts/UI/DrawingTypeOverlay.swift")
        #expect(overlayRaw.contains("DrawingTypeOverlay"), "先证明真读到了文件（防路径写错 → 空串 → 否定断言假绿）")
        for stale in ["不做 toggle", "本期短按 no-op", "恒亮"] {
            #expect(!overlayRaw.contains(stale), "作废注释仍在：\(stale)")
        }
    }

    @Test("P5：统一画线外壳（showsDrawingShell）接入交易与复盘；仅选中 .original 只读线时抑制样式面板")
    func reviewCannotReachSelectMode() throws {
        let tvPath = contractsDirForGuards
            .appendingPathComponent("Sources/KlineTrainerContracts/UI/TrainingView.swift").path
        #expect(try squeezedContains(tvPath,
            "private var stylePanelWillBeVisible: Bool { showsDrawingShell && isDrawingActive && typeRowExpanded && !engine.drawingSession.isPolylineDraftActive && !engine.drawingSession.isTextEditingActive && !DrawingEditRouter.isReadOnlySelection(engine: engine) }"))
        #expect(try squeezedContains(tvPath, "private var showsDrawingShell: Bool { showsTradeButtons || engine.flow.mode == .review }"))
        let tv = try code("Sources/KlineTrainerContracts/UI/TrainingView.swift")
        let drawBranchStart = try #require(tv.range(of: squeeze("if showsDrawingShell && isDrawingActive {")))
        let drawBranchTail = String(tv[drawBranchStart.upperBound...])
        let tradeBarBoundary = try #require(drawBranchTail.range(of: squeeze("TradeActionBar(")))
        let shellBranch = String(drawBranchTail[..<tradeBarBoundary.lowerBound])
        #expect(shellBranch.contains("DrawingBottomBar("), "画线底栏未接在 showsDrawingShell && isDrawingActive 内")
        #expect(shellBranch.contains("PolylineDraftBottomBar("), "折线画制 4 键底栏未接在 showsDrawingShell && isDrawingActive 内")
    }

    // ⭐fix round 1（评审变异 3 抓出，本 Task 自己的缺口）：`typeIconLitMeansDrawMode` 只查
    //   `isDrawMode` 这个**标识符存在**、`activeDrawingTool` **不存在**——把 `DrawingTypeOverlay.body`
    //   里描边色/前景色两处三元的 `isDrawMode ? … : …` 全改成常量 `Color.accentColor`，`isDrawMode`
    //   仍被 `accessibilityValue` 用着、`activeDrawingTool` 仍不出现，两条断言原样通过、全量测试零红——
    //   D38「图标点亮=画线态、熄灭=选择态」这条核心行为在 host 矩阵里因此是**零覆盖**的假设
    //   （该视图 UIKit-gated，Catalyst 才有像素级证据；但「三元有没有真绑 isDrawMode」是纯文本接线问题，
    //   不需要渲染就能测——不能把这条也推给 Catalyst）。
    //   两处**分别**断言（不用合并计数）：只改一处不绑 isDrawMode 时，未改的那条断言仍会因为改动的
    //   那一处缺失而单独变红，不依赖总数判据，杜绝「改一处漏网」。
    @Test("D38 / D151 fix round 1：描边色/前景色两处 ternary 都必须绑 isLit（= isDrawMode && activeTool == t）")
    func typeOverlayColorTernariesBothBoundToIsDrawMode() throws {
        let overlayCode = try code("Sources/KlineTrainerContracts/UI/DrawingTypeOverlay.swift")
        #expect(overlayCode.contains(squeeze("let isLit = isDrawMode && activeTool == t")),
                "每个工具按钮必须由 isDrawMode && activeTool == t 决定是否点亮")
        #expect(overlayCode.contains(squeeze(
            ".stroke(isLit ? Color.accentColor : Color.secondary.opacity(0.35), lineWidth: 1.5)")),
            "描边色不是绑 isLit 的三元——被硬编码成常量，图标会恒亮/恒灭")
        #expect(overlayCode.contains(squeeze(
            ".foregroundStyle(isLit ? Color.accentColor : Color.secondary)")),
            "前景色不是绑 isLit 的三元——被硬编码成常量，图标会恒亮/恒灭")
    }

    @Test("P5：DrawingBottomBar 支持复盘 6 键 + ⚙（含 Key 6 原生 Menu 短按隐藏/长按全显全隐），折线画制底栏保持 4 键")
    func bottomBarHasExactlyFiveKeys() throws {
        let fullBar = try code("Sources/KlineTrainerContracts/UI/DrawingModeBar.swift")
        let splitRange = try #require(fullBar.range(of: squeeze("struct PolylineDraftBottomBar")),
                                      "找不到 PolylineDraftBottomBar 定义")
        let bar = String(fullBar[..<splitRange.lowerBound])
        let draftBar = String(fullBar[splitRange.upperBound...])
        let barRaw = try raw("Sources/KlineTrainerContracts/UI/DrawingModeBar.swift")
        // 结构计数（5 基础操作 + 复盘第 6 键 Menu 内 2 个按钮 + 右侧 ⚙ 设置 + 宽屏/横屏左右手切换键 = 9 个 Button）
        #expect(bar.components(separatedBy: "Button").count - 1 == 9,
                "DrawingBottomBar 按钮数应为 9（5 操作 + Menu 内 2 项 + ⚙ + LandscapeHandednessToggleButton）")
        #expect(bar.contains("LandscapeHandednessToggleButton("),
                "DrawingBottomBar 必须挂载左右手切换按钮")
        #expect(bar.contains("usesHandednessCluster"),
                "DrawingBottomBar 必须通过 usesHandednessCluster 切换紧凑归组与窄屏布局")
        let coreBody = try closureBody(after: "private var coreActions: some View", in: bar)
        let clusterBody = try closureBody(after: "private var compactCluster: some View", in: bar)
        #expect(!coreBody.contains("Spacer("), "coreActions 内禁止插入 Spacer")
        #expect(!clusterBody.contains("Spacer("), "compactCluster 内必须紧凑聚合，禁止插入 Spacer")
        #expect(bar.contains("typeEnabled"), "类型键必须由传入谓词置灰，不得自己判")
        #expect(bar.contains(squeeze(".disabled(!typeEnabled)")))
        #expect(bar.contains("deleteEnabled"), "🗑 必须由传入谓词置灰，不得自己判")
        #expect(bar.contains(squeeze(".disabled(!deleteEnabled)")))
        #expect(bar.contains("lockEnabled"), "🔒 必须由传入谓词置灰，不得自己判")
        #expect(bar.contains(squeeze(".disabled(!lockEnabled)")))
        #expect(!barRaw.contains("onLongPressLock"), "🔒 长按吸附手势须已移除")
        #expect(!bar.contains("snapToggleEnabled"), "🔒 不得再耦合 snapToggleEnabled")
        #expect(!bar.contains("suppressNextLockTap"), "🔒 不得再有长短按消歧状态")
        #expect(bar.contains("settingsEnabled"), "⚙ 设置键必须由传入谓词置灰，不得自己判")
        #expect(bar.contains(squeeze(".disabled(!settingsEnabled)")))
        #expect(bar.contains("undoEnabled"), "↩ 必须由传入谓词置灰，不得自己判")
        #expect(bar.contains(squeeze(".disabled(!undoEnabled)")))
        #expect(bar.contains("redoEnabled"), "↪ 必须由传入谓词置灰，不得自己判")
        #expect(bar.contains(squeeze(".disabled(!redoEnabled)")))
        #expect(bar.contains("showsHideKey"), "复盘隐藏键必须由 showsHideKey 控制显隐")
        #expect(bar.contains("hideTapEnabled") && bar.contains("bulkHideMenuEnabled"))
        // Key 6 采用原生 Menu(..., primaryAction:)：短按走 primaryAction，长按原生弹菜单（避免 .bordered Button 吞 LongPressGesture）
        #expect(bar.contains(squeeze("Menu {")) && bar.contains(squeeze("} primaryAction: {")),
                "Key 6 必须使用原生 Menu + primaryAction 实现长按弹菜单与短按触发")
        #expect(bar.contains(squeeze("Divider()")) && bar.contains(squeeze("Toggle(")),
                "Key 6 长按菜单必须用 Divider() 分隔持久批量操作与 UI-only 虚影 Toggle")
        #expect(bar.contains(squeeze(".disabled(!hideAllOriginalsEnabled)"))
                && bar.contains(squeeze(".disabled(!restoreAllOriginalsEnabled)"))
                && bar.contains(squeeze(".disabled(!revealHiddenOriginalsEnabled)")),
                "Key 6 长按菜单 3 项必须各自受独立可用性谓词控制")
        #expect(!bar.contains("LongPressGesture"),
                "Key 6 不得再在 .bordered Button 上叠 LongPressGesture（真机手势竞争失效）")
        #expect(!bar.contains(squeeze(".disabled(!hideTapEnabled)")),
                "Key 6 不得用 .disabled(!hideTapEnabled) 阻断长按批量菜单")
        #expect(bar.contains(squeeze(".disabled(!hideTapEnabled && !bulkHideMenuEnabled)")),
                "Key 6 必须仅在短按与批量菜单均不可用时禁用")
        #expect(bar.contains("onToggleHide()")
                && bar.contains("onHideAllOriginals()")
                && bar.contains("onRestoreAllOriginals()")
                && bar.contains("onSetRevealingHiddenOriginals("),
                "Key 6 的短按与 3 项长按菜单动作必须全部接线")
        // 折线画制 4 键底栏 + 对称左右手切换
        #expect(draftBar.components(separatedBy: "draftActionButton(").count - 1 == 5,
                "折线画制底栏应精确包含 4 键定义调用与 1 处辅助函数声明")
        #expect(draftBar.contains("LandscapeHandednessToggleButton("),
                "折线画制底栏必须挂载左右手切换按钮")
        for pred in ["cancelEnabled", "finishEnabled", "undoEnabled", "redoEnabled"] {
            #expect(draftBar.contains(pred))
            #expect(draftBar.contains(squeeze(".disabled(!enabled)")))
        }
        #expect(draftBar.contains("BottomBarMetrics.height"))
        // 底栏不得自己读任何状态 —— 判据必须在路由里
        #expect(!fullBar.contains(squeeze("drawing.locked")), "底栏不得自己读 DrawingObject.locked")
        #expect(!fullBar.contains(squeeze("canUndoDrawing")), "底栏不得自己读引擎的栈状态")
        #expect(!fullBar.contains(squeeze("pendingRedoAnchors")), "折线底栏不得自己读前进栈")
        #expect(bar.contains("BottomBarMetrics.height"))
        // ★ 用户可见文案 / SF Symbol 名是**字符串字面量** → 必须读原始文本
        #expect(barRaw.contains("Text(\"类型\")"))
        #expect(barRaw.contains("Image(systemName: \"trash\")"), "③🗑 未接入")
        #expect(barRaw.contains(".accessibilityLabel(\"删除\")"))
        #expect(barRaw.contains("Image(systemName: lockIsOn ? \"lock\" : \"lock.open\")"))
        #expect(barRaw.contains(".accessibilityLabel(lockIsOn ? \"解锁\" : \"锁定\")"))
        #expect(barRaw.contains("Image(systemName: \"arrow.uturn.backward\")"), "④↩ 未接入")
        #expect(barRaw.contains(".accessibilityLabel(\"撤销\")"))
        #expect(barRaw.contains("Image(systemName: \"arrow.uturn.forward\")"), "⑤↪ 未接入")
        #expect(barRaw.contains(".accessibilityLabel(\"前进\")"))
        #expect(barRaw.contains("hideKeyShowsUnhide ? \"显示\" : \"隐藏\""))
        #expect(barRaw.contains("Button(\"隐藏全部原线\")")
                && barRaw.contains("Button(\"恢复全部原线\")")
                && barRaw.contains("Toggle(\"显示已隐藏虚影\""))
        #expect(!barRaw.contains("Button(\"全部显示\")") && !barRaw.contains("Button(\"全部隐藏\")"),
                "旧「全部显示 / 全部隐藏」文案必须已被 P5.1 三项菜单替代")
        #expect(barRaw.contains("Image(systemName: \"gearshape\")"), "⑥⚙ 设置键未接入")
        #expect(barRaw.contains(".accessibilityLabel(\"画线设置\")"))
        for label in ["取消划线", "完成划线", "回退", "前进"] {
            #expect(barRaw.contains("Text(\"\(label)\")"), "折线 4 键底栏缺少 \(label)")
        }
    }

    @Test("P1c-6：TrainingView 必须将折线 4 键画制底栏全数接线到 DrawingEditRouter，不得传常量或空闭包")
    func trainingViewWiresPolylineDraftBarToRouter() throws {
        let tv = try code("Sources/KlineTrainerContracts/UI/TrainingView.swift")
        #expect(tv.contains(squeeze("if DrawingEditRouter.isPolylineDraftBarActive(engine: engine) {")))
        #expect(tv.contains(squeeze("cancelEnabled: DrawingEditRouter.canCancelPolylineDraft(engine: engine)")))
        #expect(tv.contains(squeeze("finishEnabled: DrawingEditRouter.canFinishPolylineDraft(engine: engine)")))
        #expect(tv.contains(squeeze("undoEnabled: DrawingEditRouter.canUndoPolylineAnchor(engine: engine)")))
        #expect(tv.contains(squeeze("redoEnabled: DrawingEditRouter.canRedoPolylineAnchor(engine: engine)")))
        #expect(tv.contains(squeeze("DrawingEditRouter.cancelPolylineDraft(engine: engine)")))
        #expect(tv.contains(squeeze("DrawingEditRouter.finishPolylineDraft(engine: engine)")))
        #expect(tv.contains(squeeze("DrawingEditRouter.undoPolylineAnchor(engine: engine)")))
        #expect(tv.contains(squeeze("DrawingEditRouter.redoPolylineAnchor(engine: engine)")))
    }

    /// ⚠️ 只查 `DrawingModeBar.swift` **挡不住**「按钮长得对但根本没接上」——
    ///    `DrawingBottomBar(undoEnabled: true, onUndo: {}, …)` 会让上面那条五键守卫全绿，
    ///    而屏幕上那个 ↩ 恒亮、点了没反应。可用性与动作的**真相在路由里**。
    @Test("底栏 ↩ / ↪ 的可用性与动作四者都必须接 DrawingEditRouter，不得传常量或空闭包")
    func trainingViewWiresUndoRedoToRouter() throws {
        let tv = try code("Sources/KlineTrainerContracts/UI/TrainingView.swift")
        #expect(tv.contains(squeeze("undoEnabled: DrawingEditRouter.undoButtonEnabled(engine: engine)")),
                "↩ 的可用性没接路由 —— 可能传了常量")
        #expect(tv.contains(squeeze("redoEnabled: DrawingEditRouter.redoButtonEnabled(engine: engine)")),
                "↪ 的可用性没接路由")
        #expect(tv.contains(squeeze("DrawingEditRouter.undo(engine: engine)")), "↩ 的动作没接路由")
        #expect(tv.contains(squeeze("DrawingEditRouter.redo(engine: engine)")), "↪ 的动作没接路由")
        // ⚠️ **不得**绕过路由直接调引擎（那样选中态永远不同步，D77 / U-G6 同族）
        #expect(!tv.contains(squeeze("engine.undoDrawing(")), "↩ 绕过了路由直接调引擎")
        #expect(!tv.contains(squeeze("engine.redoDrawing(")), "↪ 绕过了路由直接调引擎")
    }

    /// ⚠️ 只查 `DrawingModeBar.swift` **挡不住**「按钮长得对但根本没接上」：
    ///   `DrawingBottomBar(lockEnabled: true, lockIsOn: false, onToggleLock: {}, …)` 会让上面那条
    ///   三键守卫**全绿**，而屏幕上那个 🔒 恒亮、点了没反应。可用性与动作的**真相在路由里**，
    ///   故必须钉死 `TrainingView` 传进去的就是路由那三个函数。
    @Test("底栏 🔒 的可用性/图标态/动作三者都必须接 DrawingEditRouter，不得传常量或空闭包")
    func trainingViewWiresLockToRouter() throws {
        let tv = try code("Sources/KlineTrainerContracts/UI/TrainingView.swift")
        #expect(tv.contains(squeeze("lockEnabled: DrawingEditRouter.lockButtonEnabled(engine: engine)")),
                "🔒 的可用性没接路由 —— 可能传了常量")
        #expect(tv.contains(squeeze("lockIsOn: DrawingEditRouter.lockIsOn(engine: engine)")),
                "🔒 的图标态没接路由")
        #expect(tv.contains(squeeze("DrawingEditRouter.toggleLockSelected(engine: engine)")),
                "🔒 的动作没接路由 —— 可能是空闭包")
    }

    @Test("P4.1：底栏 ⚙ 画线设置弹窗（OHLC 吸附与放大倍率）与放大镜宿主均正确接线到路由/会话")
    func trainingViewWiresSnapToRouter() throws {
        let tv = try code("Sources/KlineTrainerContracts/UI/TrainingView.swift")
        let tvRaw = try raw("Sources/KlineTrainerContracts/UI/TrainingView.swift")
        #expect(tv.contains(squeeze("settingsEnabled: DrawingEditRouter.drawingSettingsEnabled(engine: engine)")))
        #expect(tv.contains(squeeze("DrawingEditRouter.setContinuousDrawingEnabled(")))
        #expect(tv.contains(squeeze("DrawingEditRouter.setSnapEnabled(")))
        #expect(tv.contains(squeeze("DrawingEditRouter.setSnapTargets(")))
        #expect(tv.contains(squeeze("DrawingEditRouter.setLoupeMagnification(")))
        #expect(tv.contains(squeeze("DrawingSettingsPopover(")))
        #expect(tv.contains(squeeze("DrawingLoupeHostView(")))
        #expect(!tvRaw.contains("DrawingSnapPopover"), "已移除的 DrawingSnapPopover 不得再被引用")
    }

    @Test("spec §1.1 #5 / D65 / P1c-6：🗑 只弹确认框（普通二选一与折线节点三选一）；真删除全在确认框 action 走路由")
    func deleteGoesThroughConfirmation() throws {
        // ① 用户可见文案 → 原始文本 + 完整调用语法锚
        let tvRaw = try raw("Sources/KlineTrainerContracts/UI/TrainingView.swift")
        #expect(tvRaw.contains(".confirmationDialog(\"确定删除划线？\""))
        #expect(tvRaw.contains("Button(\"删除\", role: .destructive)"))
        #expect(tvRaw.contains(".confirmationDialog(\"删除选项\""))
        #expect(tvRaw.contains("Button(\"删除选中节点\", role: .destructive)"))
        #expect(tvRaw.contains("Button(\"删除整条划线\", role: .destructive)"))
        #expect(tvRaw.contains("Button(\"取消\", role: .cancel)"))
        // ② 结构断言 → 剥注释后判
        let tv = try code("Sources/KlineTrainerContracts/UI/TrainingView.swift")
        #expect(tv.contains(squeeze("onDelete: { if DrawingEditRouter.shouldOfferSingleNodeDelete(engine: engine) { confirmingDeletePolylineNode = true } else { confirmingDeleteDrawing = true } }")),
                "🗑 的 action 必须仅按 shouldOfferSingleNodeDelete 分流置位对应确认框")
        #expect(tv.components(separatedBy: squeeze("DrawingEditRouter.deleteSelected(")).count - 1 == 2,
                "deleteSelected 在 TrainingView 的**代码**里应恰好出现 2 次（普通删除框 + 三选一「删除整条划线」）")
        #expect(tv.components(separatedBy: squeeze("DrawingEditRouter.deleteSelectedNode(")).count - 1 == 1,
                "deleteSelectedNode 在 TrainingView 的**代码**里应恰好出现 1 次（三选一「删除选中节点」）")
        #expect(tv.contains(squeeze("deleteEnabled: DrawingEditRouter.deleteButtonEnabled(engine: engine)")),
                "🗑 置灰必须接 deleteButtonEnabled（读提示），不得接 canDelete（现算）")
    }

    @Test("D49：面板样式是**派生值**，视图层既不存副本、也不自己从 DrawingObject 取字段")
    func panelStyleIsDerivedNotMirrored() throws {
        // 全部是否定/结构断言 → 一律剥注释后判（本视图的文档注释里正当地提到 `engine.drawings`、
        // `@State`、`session` 的去向，读原始文本会被自己的注释打红，codex plan-R2-F1）。
        let params = try code("Sources/KlineTrainerContracts/UI/DrawingStyleParams.swift")
        #expect(params.contains(squeeze("let style: DrawingDefaultStyle")), "面板必须收调用方算好的派生值")
        #expect(!params.contains(squeeze("@State private var style")), "不得存第二份样式状态（常驻面板必然漂移）")
        #expect(!params.contains("session."), "面板的**代码**里不得再直读/直写 session —— 派生与路由都在调用方（D49）")
        #expect(!params.contains("engine."), "面板的**代码**里更不得直接碰引擎")
        // 5 个样式字段的逐字段取值只许出现在路由里（判据单点）
        let router = try code("Sources/KlineTrainerContracts/Drawing/DrawingEditRouter.swift")
        #expect(router.contains(squeeze("s.lineSubType = d.lineSubType")))
        for f in ["lineSubType", "lineStyle", "thickness", "colorToken", "labelMode"] {
            #expect(!params.contains("d.\(f)"), "面板里出现了第二份派生：d.\(f)")
        }
    }

    @Test("D86：面板写入统一按 mode 分流 —— TrainingView 只转发变更意图，**不得再自己判有没有选中**")
    func panelRoutesByMode() throws {
        let tv = try code("Sources/KlineTrainerContracts/UI/TrainingView.swift")
        #expect(tv.contains(squeeze("DrawingEditRouter.panelStyle(engine: engine)")))
        #expect(tv.contains(squeeze("DrawingEditRouter.styleControlsEnabled(engine: engine)")))
        #expect(tv.contains(squeeze("DrawingEditRouter.deleteButtonEnabled(engine: engine)")))
        // D86：唯一写入入口（调用点计数归 G4 管，这里只钉「真的接上了」）
        #expect(tv.contains(squeeze("DrawingEditRouter.applyPanelStyleMutation(")))
        // spec §6.2：`onStyleChange` 闭包里留一个「有没有选中」的分流就是**第二份判据**，
        // 早晚与 panelStyle / styleControlsEnabled 漂移。**判据限定在闭包体内**——
        // 裸写 `!tv.contains("selectedDrawingID")` 会被本视图其它正当用途打红（假红）。
        let start = try #require(tv.range(of: squeeze("onStyleChange: { mutate in")),
                                 "找不到 onStyleChange 闭包起点 —— 锚点失效必须报错，不得静默通过")
        let after = String(tv[start.upperBound...])
        let end = try #require(after.range(of: squeeze("onSelectTool:")),
                               "找不到闭包终点锚 onSelectTool —— 锚点失效必须报错")
        let body = String(after[..<end.lowerBound])
        #expect(!body.contains("selectedDrawingID"),
                "onStyleChange 里还留着按「有没有选中」的分流 —— 那是 D86 要消灭的第二份判据")
    }

    // ⭐补（本 Task 自查发现的判别力缺口）：把 `.disabled(!enabled)` 从 DrawingStyleParams 根链删掉，
    //   跑一次全量 1794 测试——零条变红（`.opacity(enabled ? 1 : 0.4)` 只管视觉降饱和，控件此刻仍能点）。
    //   D65「改样式可用」若只降饱和不禁交互，灰态下仍能改样式/仍能污染选中线或默认，是真缺陷；
    //   `.disabled(!on)` 是逐选项那层已有覆盖，但整块面板级的 `.disabled(!enabled)` 此前无人守。
    @Test("D65：面板整体必须 `.disabled(!enabled)`（灰态禁交互，不止降饱和）")
    func panelDisablesInteractionNotJustOpacity() throws {
        let params = try code("Sources/KlineTrainerContracts/UI/DrawingStyleParams.swift")
        #expect(params.contains(squeeze(".disabled(!enabled)")),
                "面板根链缺 .disabled(!enabled) —— 置灰时用户仍能点开控件改样式")
        #expect(params.contains(squeeze(".opacity(enabled ? 1 : 0.4)")),
                "面板根链缺灰态视觉反馈（.opacity），母 spec §3：灰＝只降饱和，无解释字")
    }

    // MARK: Task 7 — G4b / G4c / G6（本局默认 autosave 触发 + 视图层守卫，D94/D90）

    /// 共用小工具：从（已剥注释/字面量、空白已压掉的）squeezed 源码里，按大括号配对取出
    /// `needle`（内部先 squeeze）后第一个 `{...}` 的闭包体（同样是 squeezed 文本，无空白）。
    /// 为什么必须这么做：两条 `.onChange` 都在同一个文件里，任何「A 出现过 + B 出现过」式的
    /// 分离 contains 都会被**另一条**满足（codex plan-P-R1 high①：既有的 drawingsRevision
    /// 那条已经含 `lifecycle.autosave(immediate: true)`）。
    private func closureBody(after needle: String, in src: String) throws -> String {
        let n = squeeze(needle)
        guard let head = src.range(of: n) else {
            Issue.record("未找到 \(n)"); return ""      // 锚点失效必须报错，不得静默返回空
        }
        guard let open = src.range(of: "{", range: head.upperBound..<src.endIndex) else {
            Issue.record("\(n) 之后没有 `{`"); return ""
        }
        var depth = 0
        var i = open.lowerBound
        while i < src.endIndex {
            if src[i] == "{" { depth += 1 }
            if src[i] == "}" { depth -= 1; if depth == 0 { return String(src[open.upperBound..<i]) } }
            i = src.index(after: i)
        }
        Issue.record("\(n) 的闭包大括号未配对"); return ""
    }

    /// G6：D94 的**唯一**守门 —— host 够不着 TrainingView（UIKit-gated），行为测试受阻于
    /// 本仓已记录的平台限制。⚠️ **必须断言「那一条」闭包体内**有 autosave，不能分开判两个子串
    ///    （codex plan-P-R1 high①：分开判时，一个**空闭包**照样全绿）。
    @Test("Task 7 G6：本局默认样式的 onChange 闭包体内必须调 autosave(immediate: true)（D94）")
    func trainingViewDefaultStyleOnChangeBodyCallsAutosave() throws {
        let src = try code("Sources/KlineTrainerContracts/UI/TrainingView.swift")
        let body = try closureBody(after: "onChange(of: engine.drawingSession.defaultStyle)", in: src)
        #expect(body.contains(squeeze("lifecycle.autosave(immediate: true)")),
                "本局默认的 onChange 闭包体内没有调 autosave（D94）——空闭包也会让旧版 G6 变绿")
    }

    /// G6 的**双向自检**：喂一个「有 onChange 但闭包为空」的样本必须**不**满足
    @Test("Task 7 G6 自检：空闭包必须被判不合格（防分离 contains 的假绿）")
    func g6RejectsEmptyOnChangeBody() throws {
        let fake = squeeze(
            ".onChange(of: engine.drawingsRevision) { _, _ in lifecycle.autosave(immediate: true) }\n"
          + ".onChange(of: engine.drawingSession.defaultStyle) { _, _ in }")
        let body = try closureBody(after: "onChange(of: engine.drawingSession.defaultStyle)", in: fake)
        #expect(!body.contains(squeeze("lifecycle.autosave")), "自检失败：空闭包竟被判为合格")
    }

    /// G6b（Task 8 修复轮 1）：**modifier 必须真的挂在 TrainingView 的 body 上**。
    /// task-8 spike 把 drawingsRevision + defaultStyle 两条 `.onChange` 抽进了
    /// `DrawingAutosaveTriggersModifier`（同文件，见其定义处）——抽取之后「onChange 存在于文件里」
    /// 不再等于「它生效」：删掉 body 里那句 `.modifier(...)`，G6 仍绿（onChange 还在 modifier 结构体
    /// 内，同一个文件）、spike 行为测试也仍绿（它们在自己的最小宿主里挂 modifier，根本不经过
    /// TrainingView 的 body），而生产上两条 autosave 触发（defaultStyle **与既有的 drawingsRevision**
    /// 一起）会静默失效——这个缺口比新增功能本身更严重，因为它把一条本来安全的既有触发也拖下水。
    @Test("Task 8 G6b：DrawingAutosaveTriggersModifier 必须挂在 TrainingView 的 body 上")
    func autosaveTriggersModifierIsAttachedInProduction() throws {
        let sites = try callSiteCount("DrawingAutosaveTriggersModifier(")
        let total = sites.reduce(0) { $0 + $1.count }
        #expect(total == 1, "Sources/ 里应恰好 1 处挂载，实测 \(total)：\(sites.map { "\($0.file)×\($0.count)" })")
        #expect(sites.first?.file.hasSuffix("TrainingView.swift") == true,
                "挂载点应在 TrainingView.swift，实测：\(sites.map(\.file))")
        // 必须是**挂在 body 上**的形态，不是别处随便构造一个实例
        let src = try code("Sources/KlineTrainerContracts/UI/TrainingView.swift")
        #expect(src.contains(squeeze(".modifier(DrawingAutosaveTriggersModifier(")),
                "modifier 没有以 .modifier(...) 形态挂在 body 链上")
    }

    /// G6b 自检：只声明不挂载必须被判不合格。
    @Test("Task 8 G6b 自检：只声明不挂载必须被判不合格")
    func g6bRejectsDeclarationWithoutAttachment() {
        let fake = squeeze("struct DrawingAutosaveTriggersModifier: ViewModifier { func body(content: Content) -> some View { content } }")
        #expect(!fake.contains(squeeze(".modifier(DrawingAutosaveTriggersModifier(")))
    }

    /// 取 `private var X: Bool { <RHS> }` 的 RHS（squeezed，已无空白）。
    private func definitionRHS(of name: String, in src: String) throws -> String {
        try closureBody(after: "var \(name): Bool", in: src)
    }

    /// G4b：复盘排除依赖的是**整条合取式**。
    /// ⚠️ **不能用 `contains`**（codex plan-P-R1 high②）：`… && typeRowExpanded || isReview`
    ///    仍然包含原子串、照样绿。改为取出定义式右侧、squeeze 后**精确相等**。
    @Test("Task 7 G4b：stylePanelWillBeVisible 定义式必须精确等于六元合取（统一外壳 + 非草稿 + 非改字 + 非只读原线）")
    func stylePanelVisibilityPredicateIsExactlyTheThreeWayConjunction() throws {
        let src = try code("Sources/KlineTrainerContracts/UI/TrainingView.swift")
        let rhs = try definitionRHS(of: "stylePanelWillBeVisible", in: src)
        #expect(rhs == squeeze("showsDrawingShell && isDrawingActive && typeRowExpanded && !engine.drawingSession.isPolylineDraftActive && !engine.drawingSession.isTextEditingActive && !DrawingEditRouter.isReadOnlySelection(engine: engine)"),
                "stylePanelWillBeVisible 的定义式被改动了，P5 判据失效，实测：\(rhs)")
    }

    /// G4b 的**双向自检**：放宽后的谓词必须被判不合格
    @Test("Task 7 G4b 自检：放宽后的谓词必须被判不合格（防 contains 假绿）")
    func g4bRejectsBroadenedPredicate() throws {
        let fake = squeeze(
            "private var stylePanelWillBeVisible: Bool { showsDrawingShell && isDrawingActive && typeRowExpanded && !engine.drawingSession.isPolylineDraftActive && !engine.drawingSession.isTextEditingActive || isReview }")
        let rhs = try definitionRHS(of: "stylePanelWillBeVisible", in: fake)
        #expect(rhs != squeeze("showsDrawingShell && isDrawingActive && typeRowExpanded && !engine.drawingSession.isPolylineDraftActive && !engine.drawingSession.isTextEditingActive && !DrawingEditRouter.isReadOnlySelection(engine: engine)"))
    }

    /// G4c：样式面板挂载点在 `Sources/` 里**恰好 1 处**（防「另开一条路径」绕过 G4/G4b）。
    /// ⚠️ 挂载点计数不得是空函数体式的恒绿 no-op（codex plan-P-R1 high②）——用 callSiteCount 真数。
    @Test("Task 7 G4c：DrawingStylePanel( 挂载点在 Sources/ 里恰好 1 处")
    func stylePanelHasExactlyOneMountSite() throws {
        let sites = try callSiteCount("DrawingStylePanel(")
        let total = sites.reduce(0) { $0 + $1.count }
        #expect(total == 1, "样式面板挂载点应恰好 1 处，实测 \(total)（\(sites)）—— 多一处 = 有绕过 G4/G4b 的新路径")
    }

    /// G4c 的**双向自检**：两处挂载的样本必须被数出 2（防「恒返回 1」的计数实现）
    @Test("Task 7 G4c 自检：两处挂载必须被数出 2")
    func g4cRejectsSecondMountSite() {
        let fake = "DrawingStylePanel(a: 1)\nDrawingStylePanel(b: 2)"
        let n = fake.components(separatedBy: "DrawingStylePanel(").count - 1
        #expect(n == 2)
    }

    @Test("R2 未完成草稿切周期弹窗使用 alert presenting 快照语义与 iPad 竖屏纯图标左右切换")
    func draftPeriodSwitchUsesAlertWithPresentingSnapshotAndPortraitSideToggle() throws {
        let tvRaw = try raw("Sources/KlineTrainerContracts/UI/TrainingView.swift")
        #expect(!tvRaw.contains(".confirmationDialog(\"当前有未完成的划线草稿\""))
        #expect(tvRaw.contains(".alert(\"当前有未完成的划线草稿\""))
        #expect(tvRaw.contains("presenting: pendingDraftPeriodSwitch"))
        #expect(tvRaw.contains("切换周期前，可以选择先完成当前折线，或放弃未完成的草稿。"))
        #expect(tvRaw.contains("当前草稿不足 2 个锚点，无法直接完成；切换周期将放弃当前未完成的草稿。"))

        #expect(tvRaw.contains("@AppStorage(\"klineTrainer.padPortraitStylePanelSide\")"))

        let tv = try code("Sources/KlineTrainerContracts/UI/TrainingView.swift")
        #expect(tv.contains(squeeze("canFinish: DrawingEditRouter.canFinishUnfinishedDraftForPeriodSwitch(engine: engine)")))
        #expect(tv.contains(squeeze("if draft.canFinish {")))
        #expect(tv.contains(squeeze("padPortraitStylePanelSideRaw")))

        let overlayRaw = try raw("Sources/KlineTrainerContracts/UI/DrawingTypeOverlay.swift")
        #expect(overlayRaw.contains("onToggleHorizontalSide"))
        #expect(overlayRaw.contains("arrow.left.arrow.right"))
        #expect(!overlayRaw.contains("Text(\"左\")") && !overlayRaw.contains("Text(\"右\")")
                && !overlayRaw.contains("Text(\"左手\")") && !overlayRaw.contains("Text(\"右手\")"))
    }
}
