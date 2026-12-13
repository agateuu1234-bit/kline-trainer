// ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingEditRouter.swift
// PR-4（1b-i 切片4）：选中对象的**唯一**写入路由 + D65 两个可用性谓词。
//
// 为什么单独一个类型而不是塞进 View：
//   ① D62/D51 要求 `updateDrawingStyle` / `deleteDrawing(id:)` 在 `Sources/` 里**恰好一个**调用点，
//      且那一处必须已先验 `visibleGeometry`；把它固定在一个无 UIKit 的类型里，源码守卫的白名单
//      就只需放行一个文件，SwiftUI 那边加多少控件都不会再开新的写入口。
//   ② 无 UIKit ⇒ host `swift test` 就能跑——几何门 / 确认框时间窗 / 失败原因 × 选中生命期
//      这些最危险的判据不必赌 Catalyst 才有证据。
// 本类型**不持有任何状态**：所有输入都从 engine / session 现读，所有判据都是纯函数。
import CoreGraphics

@MainActor
enum DrawingEditRouter {

    /// 选中线此刻在 `selectedPanel` 上几何可见吗（D63 的「几何性可见」维度）。
    /// 判据**复用** `DrawingToolRegistry.tools[drawing.toolType]?.isVisible`（`isDrawingVisible`，与渲染 / 命中同一个实现，D40），
    /// 视口取 `session.viewportMapper(for: selectedPanel)` —— 即那个面板**真实渲染用过**的视口。
    /// 任何一环缺失（无选中 / 无视口 / 线已不在 `drawings` / 未注册）一律 **false（fail-closed）**：
    /// 判不了就不许动，绝不乐观放行。
    private static func isDrawingVisible(_ drawing: DrawingObject, mapper: CoordinateMapper) -> Bool {
        guard let tool = DrawingToolRegistry.tools[drawing.toolType] else { return false }
        return tool.isVisible(drawing: drawing, mapper: mapper)
    }

    /// 当前选中的那条线（不存在 / 不唯一 / **不在渲染可见集合里** → nil，D66：绝不"取第一条碰到的"）。
    ///
    /// ⚠️ **必须从 `RenderStateBuilder.visibleDrawings` 里取，不能从 `engine.drawings` 里取**
    /// （codex plan-R5-F1）：后者只是全局数组，**不含** D40 那三条判据——review 叠加层 /
    /// `belongsToPanel`（D29 周期归属 + 同周期 fail-safe）/ `revealTick <= tick` 渐显。
    /// 只按 id 从全局数组捞，等于把 D63 的**结构性**可见维度整个略过，只重算了几何那一半：
    /// 一条**渲染不出、也命不中**的线（迁到了另一面板 / 渐显未到），只要价位恰好映进
    /// `selectedPanel` 就能通过几何检查 → **可被改样式、可被不可逆删除**。
    /// 「结构性不可见时选中会被别处清掉」是靠**事件**（切周期善后）保证的，而 D64 的全部论点就是
    /// **能从状态算出来的就不要靠事件传递**——我对「存在性」维度守了这条纪律，这里必须一并守。
    /// `visibleDrawings` **没有 mapper**、只判结构 → 几何性不可见的线**仍在**集合里（D63 分流照旧：
    /// 保留选中、面板照常回显、只是控件灰），不会把 D63 退化成「一平移就丢选中」。
    private static func uniqueSelectedEntry(engine: TrainingEngine) -> (drawing: DrawingObject, layer: DrawingLayer)? {
        guard let id = engine.drawingSession.selectedDrawingID, !id.isEmpty,
              let panel = engine.drawingSession.selectedPanel else { return nil }
        let visible = RenderStateBuilder.visibleDrawingsWithLayers(
            engine: engine,
            panel: panel,
            tick: engine.tick.globalTickIndex,
            revealingHiddenOriginals: engine.drawingSession.revealingHiddenOriginals
        ).entries
        let matches = visible.filter { entry in
            guard entry.drawing.id == id else { return false }
            if engine.flow.mode == .review, let selectedLayer = engine.drawingSession.selectedLayer {
                return entry.layer == selectedLayer
            }
            return true
        }
        return matches.count == 1 ? matches.first : nil
    }

    private static func uniqueSelected(engine: TrainingEngine) -> DrawingObject? {
        uniqueSelectedEntry(engine: engine)?.drawing
    }

    /// ⚠️ 目标对象**经 `uniqueSelected` 取**（见其头注，codex plan-R5-F1）—— 那里已经把
    /// 「结构性可见」（`visibleDrawings` 的三条判据）挡在前面；本函数只负责**几何**那一层。
    /// 两层叠起来才等于「屏幕上真的看得见这条线」。
    static func selectionGeometryVisible(engine: TrainingEngine) -> Bool {
        let session = engine.drawingSession
        guard let panel = session.selectedPanel,
              let mapper = session.viewportMapper(for: panel),
              let drawing = uniqueSelected(engine: engine) else { return false }
        return isDrawingVisible(drawing, mapper: mapper)
    }

    /// D135d：拖动进行中，选中对象的**所有**写入面一律拒，且控件**真的变灰**。
    ///
    /// ⛔ 读的是 **`nodeDragOwner`**（参与 observation 的那一半），⛔ 不得读 `nodeDragCurrent`
    /// —— 读错了 host 测**照样全绿**（两半的值一致），而真机上 SwiftUI 建不起依赖、控件不变灰。
    ///
    /// **⭐ 置灰必须是真的变灰**，不是「亮着、点了没反应」—— 后者在本仓是具名缺陷（1b-i PR-2 交接②）。
    ///
    /// P1c 第 3 片 Task 11（订正 3）：由 `private` 放宽到 `internal`（module-wide）——
    /// `ChartContainerView.Coordinator.handleDrawingTap` 的 `.select` 分支需要复用**这一个**判据
    /// 挡「拖动进行中 tap 未命中 ⇒ 不得清空选中」（D135c / spec `:253` 的 tap 清空支）。
    /// ⛔ **不新写一份**「拖动中」判断 —— 同一事实两份副本是本仓记过的缺陷来源。
    static func nodeDragInFlight(engine: TrainingEngine) -> Bool {
        engine.drawingSession.nodeDragOwner != nil
    }

    // MARK: 可用性谓词（D65）—— **必须与引擎门逐条对齐**

    // ⚠️ `uniqueSelected` 已在 Task 2 Step 4 随本文件建好（`selectionGeometryVisible` 依赖它），**本 Task 不要重复定义**。

    /// 与引擎写入门**同作用域**的 id 唯一性（`TrainingEngine.updateDrawingStyle:1159` /
    /// `deleteDrawing(id:):1112` 都在**整个** `drawings` 上数）。
    /// ⚠️ 必须与 `uniqueSelected` 的**可见域**唯一性分开（整支 codex R1）：后者服务 D49 回显
    /// （面板仍显示那条看得见的线），前者服务可用性谓词（控件置灰）。两者合起来 = 「看得见、改不动」，
    /// 与 locked / 未来数据线同一套待遇。若谓词沿用可见域判据，一份可见 + 一份隐藏的重复 id 会让
    /// 控件亮着、点了却被引擎拒 → 正是 PR-2 交接② 点名的「控件亮着、点了没反应」。
    private static func idIsGloballyUnique(engine: TrainingEngine, id: DrawingID) -> Bool {
        let drawings = (engine.flow.mode == .review) ? engine.reviewDrawings : engine.drawings
        return drawings.filter { $0.id == id }.count == 1
    }

    /// P5（D213）：复盘模式下选中 `.original` 层（原训练线）时严格只读，不可编辑/改样式/拖节点/锁/删，仅可隐藏/显示。
    static func isReadOnlySelection(engine: TrainingEngine) -> Bool {
        guard engine.flow.mode == .review,
              engine.drawingSession.selectedDrawingID != nil else { return false }
        if engine.drawingSession.selectedLayer == .original { return true }
        if engine.drawingSession.selectedLayer == .review { return false }
        return uniqueSelectedEntry(engine: engine)?.layer == .original
    }

    internal static func editableIgnoringGeometry(engine: TrainingEngine) -> Bool {
        guard !isReadOnlySelection(engine: engine),
              let entry = uniqueSelectedEntry(engine: engine) else { return false }
        if engine.flow.mode == .review, entry.layer != .review { return false }
        let d = entry.drawing
        guard idIsGloballyUnique(engine: engine, id: d.id) else { return false }
        guard !d.locked else { return false }
        guard DrawingStyleAvailability.isEditableToolType(d.toolType) else { return false }
        let lossy = (engine.flow.mode == .review) ? engine.loadedReviewLossy : engine.loadedDrawingsLossy
        return !lossy.hasKnownFutureEnumValues(liveIds: [d.id])
            && !lossy.hasKnownFutureFields(liveIds: [d.id])
    }

    /// D134e：节点拖动的**非几何前置条件**，探针与 `.began` 的复核**调同一个**。
    ///
    /// ⛔ **这是唯一一份清单** —— 上一稿把它写成散文让调用方各自照抄，于是复核只引用了一个
    /// **子集**，「第二份更弱的副本」立刻长了出来（spec 第 7 轮评审）。
    ///
    /// ⛔ **本函数不做几何命中**（`hitTestNode`）：那是几何层，只有探针问，复核**绝不重问**（D140b）。
    ///
    /// `point` 的契约（D134e）：探针传**那一次触摸的按下点**，复核传**候选记下的那个按下点**
    /// ——⇒ 同一个点。坐标空间一律是**本面板视图的局部坐标**，与 `PanelShield.rect`
    /// （`DrawingSession.swift:223` 注释「面板局部坐标」）和 `handleDrawingTap` 拿到的 `point` 同一空间。
    static func passesPanelShields(session: DrawingSession, panel: PanelId, point: CGPoint) -> Bool {
        let key = panel == .upper ? 0 : 1
        switch session.shield[key] ?? .unshielded {
        case .unshielded:       break
        case .pending:          return false
        case .rect(let shield): if shield.contains(point) { return false }
        }
        if let inputShield = session.textInputShields[key], inputShield.contains(point) {
            return false
        }
        return true
    }

    static func nodeDragPreconditions(engine: TrainingEngine, panel: PanelId, point: CGPoint) -> Bool {
        let session = engine.drawingSession
        // ① 选择态，或 D174 2A：画线态且当前无未成形 pending（如刚提交并自动选中后直接拖节点微调）
        guard session.drawingModeActive,
              session.mode == .select || (session.mode == .draw && session.pendingAnchors.isEmpty && !session.isPolylineDraftActive)
        else { return false }
        // ② 本面板就是 selectedPanel：选中是 (selectedPanel, selectedDrawingID) 二元组（D41）。
        //    ⛔ 少了它，选中在上面板时下面板按同一屏幕位置也会拖动上面板的线。
        guard session.selectedPanel == panel else { return false }
        // ③ 盾：与 handleDrawingTap（ChartContainerView.swift:353-357）同判据
        guard passesPanelShields(session: session, panel: panel, point: point) else { return false }
        // D191：底栏安静输入条挂起（!isKeyboardFocused）且处于既有 .text 气泡的 .editing 态时允许直接拖移；
        // 键盘弹出中或新建草稿（.creating）尚未定稿时仍拒收拖动。
        if let edit = session.activeTextEdit {
            guard !edit.isKeyboardFocused,
                  case .editing(let editingID, _) = edit.kind,
                  session.selectedDrawingID == editingID
            else { return false }
        }
        // ④ 引擎所有**不需要 mapper 就能判**的拒收门 —— ⛔ 不在这里重抄一份（D134b）
        return editableIgnoringGeometry(engine: engine)
    }

    private static func activePolylineDraftSession(engine: TrainingEngine, panel: PanelId) -> DrawingSession? {
        guard !nodeDragInFlight(engine: engine),
              isPolylineDraftBarActive(engine: engine) else { return nil }
        let session = engine.drawingSession
        guard session.pendingAnchorPanel == panel,
              !session.pendingAnchors.isEmpty else { return nil }
        return session
    }

    /// 折线草稿态直接拖动已落锚点的前置门控（严格限定 `.polyline` 草稿非 review 态且归属本面板 + 无盾遮挡）。
    static func polylineDraftNodeDragPreconditions(engine: TrainingEngine, panel: PanelId, point: CGPoint) -> Bool {
        guard let session = activePolylineDraftSession(engine: engine, panel: panel) else { return false }
        return passesPanelShields(session: session, panel: panel, point: point)
    }

    /// 折线草稿态轻点：若命中已有 `.real` 节点则切换 `◎` 焦点并返回 `true`（吞掉落锚），否则返回 `false` 交给正常加锚。
    @discardableResult
    static func handlePolylineDraftNodeTapIfHit(
        point: CGPoint,
        panel: PanelId,
        mapper: CoordinateMapper,
        engine: TrainingEngine,
        hitRadius: CGFloat = DrawingNodeGeometry.hitRadius
    ) -> Bool {
        guard let session = activePolylineDraftSession(engine: engine, panel: panel) else { return false }
        guard let idx = DrawingPendingGeometry.hitTestNode(
            anchors: session.pendingAnchors,
            point: point,
            mapper: mapper,
            hitRadius: hitRadius
        ) else { return false }
        session.focusPolylineDraftNode(at: idx)
        return true
    }

    /// 「删除可用」的**非几何分量** —— 与上者共享 review / 唯一 / `locked` 三个分量，
    /// **不含**未来数据与工具两个分量：删整条不产生"部分抹除"（raw 随之整体移除），
    /// 且它是这类线唯一的用户侧处置通道（D61）。与引擎 `deleteDrawing(id:)` 的三道门逐条对齐。
    private static func deletableIgnoringGeometry(engine: TrainingEngine) -> Bool {
        guard !isReadOnlySelection(engine: engine),
              let entry = uniqueSelectedEntry(engine: engine) else { return false }
        if engine.flow.mode == .review, entry.layer != .review { return false }
        let d = entry.drawing
        guard idIsGloballyUnique(engine: engine, id: d.id) else { return false }
        return !d.locked
    }

    // MARK: 两个读法（PD2）—— 几何**现算**给写入路由，几何**读 observable 提示**给 UI 置灰

    /// **路由用**（唯一的门）：几何现算。
    static func canEditStyle(engine: TrainingEngine) -> Bool {
        editableIgnoringGeometry(engine: engine) && selectionGeometryVisible(engine: engine)
    }

    /// **路由用**（唯一的门）：几何现算。
    static func canDelete(engine: TrainingEngine) -> Bool {
        deletableIgnoringGeometry(engine: engine) && selectionGeometryVisible(engine: engine)
    }

    /// **UI 用**：5 组样式控件是否可用。
    /// ⚠️ 两处刻意与上面不同，**都不是笔误**（codex plan-R1-F1/F2）：
    ///   ① **无选中 → 恒可用**：此刻面板在改「下一条线的默认」，与任何线的状态无关。
    ///      写成 `canEditStyle` 会让无选中时控件全灰 —— 那是 1a-iii 就有的能力，会被直接回归掉
    ///      （验收 #13：取消选中后改默认、再画一条新线）。
    ///   ② 几何读 **observable** 的 `selectionGeometryVisible`，**不是**现算：
    ///      mapper 是 `@ObservationIgnored`，UI 若走现算，SwiftUI 建立不了依赖 →
    ///      平移到线看不见时**不重绘** → 控件停在旧状态（验收 #18c 失效）。
    ///      提示陈旧最坏只是晚一帧，写入仍会被 `canEditStyle` 那道现算的门拦住。
    static func styleControlsEnabled(engine: TrainingEngine) -> Bool {
        // D86（自动选中 spec §6.1 第二张表）：分流判据是 `session.mode`，不再是「有没有选中」。
        // 画线态**恒可用** —— 面板此刻改的是「本局默认」（必然写得进去），与任何线的状态无关；
        // 锁定的线只该让**附带的** `applyStyle` 被拒（§6.3 #2：灰只降饱和、绝不写解释文案），
        // 不该把面板整个灰掉。
        guard engine.drawingSession.mode == .select else { return true }
        guard engine.drawingSession.selectedDrawingID != nil else { return true }   // ①
        return !nodeDragInFlight(engine: engine)                                    // D135d
            && editableIgnoringGeometry(engine: engine)
            && engine.drawingSession.selectionGeometryVisible                        // ②
    }

    /// **UI 用**：🗑 是否可用。与 `styleControlsEnabled` **刻意不对称**——无选中时 🗑 没有操作对象，
    /// 恒灰（spec §1.1 #1 原文：「无选中时灰」）。几何同样读 observable 提示（理由同上）。
    static func deleteButtonEnabled(engine: TrainingEngine) -> Bool {
        !nodeDragInFlight(engine: engine)                              // D135d
            && deletableIgnoringGeometry(engine: engine)
            && engine.drawingSession.selectionGeometryVisible
    }

    // MARK: D49 面板派生样式（**唯一**一处从 DrawingObject 取 5 个样式字段）

    /// 常驻面板此刻该显示的样式：有选中 → 那条线的当前样式；无选中 → 「下一条线的默认」。
    /// **是每次求值现算的派生值，不是拷贝进某个 @State 的副本**（D49：常驻面板长期存活，
    /// 任何第二份样式状态都会与 `engine.drawings` 里的真值漂移）。
    /// D148：当前样式面板作用域对应的工具类型。
    /// 选择态 + 有唯一选中 → 取该选中线自身的 `toolType`；否则取会话激活工具（默认 `.horizontal`）。
    static func panelToolType(engine: TrainingEngine) -> DrawingToolType {
        let session = engine.drawingSession
        if session.mode == .select, let selected = uniqueSelected(engine: engine) {
            return selected.toolType
        }
        return session.activeDrawingTool ?? .horizontal
    }

    /// D151：类型行工具点击分发单点（点亮工具再点退入 `.select`，切工具进 `.draw` 丢 pending 并保撤销栈）。
    static func selectOrToggleTool(_ tool: DrawingToolType, engine: TrainingEngine) {
        guard DrawingToolType.implemented.contains(tool) else { return }
        if engine.drawingSession.isTextEditingActive {
            _ = commitOrCancelTextEdit(engine: engine)
        }
        let session = engine.drawingSession
        if session.mode == .draw && session.activeDrawingTool == tool {
            session.setMode(.select)
        } else {
            session.activate(tool: tool)
        }
    }

    static func panelStyle(engine: TrainingEngine) -> DrawingDefaultStyle {
        // D86 / D149（Q18）：画线态或无选中时显示默认样式按当前工具投影后的结果，绝不改写 canonical defaultStyle。
        guard engine.drawingSession.mode == .select,
              let d = uniqueSelected(engine: engine) else {
            return engine.drawingSession.defaultStyle.sanitized(for: panelToolType(engine: engine))
        }
        return styleFields(of: d)
    }

    /// 从一条线上取 5 个样式字段。**`Sources/` 里唯一一处从 `DrawingObject` 取样式**（D49）。
    /// ⚠️ 它服务两个**不同的问题**：`panelStyle` 的选择态分支问「面板显示什么」，
    ///    Task 6 的 `selectedLineStyle` 问「改线时从哪儿起算」。两者在画线态**刻意不同**
    ///    （前者取默认、后者取线）—— 合并成一个函数正是 codex spec-R9 那条 high 的来源
    ///    （§6.4：「单一真相」是对同一个问题只留一个答案，不是对两个问题共用一个函数）。
    private static func styleFields(of d: DrawingObject) -> DrawingDefaultStyle {
        var s = DrawingDefaultStyle()
        s.lineSubType = d.lineSubType
        s.lineStyle = d.lineStyle
        s.thickness = d.thickness
        s.colorToken = d.colorToken
        s.labelMode = d.labelMode
        return s
    }

    // MARK: 两条写入路由（`Sources/` 里 updateDrawingStyle / deleteDrawing(id:) 的**唯一**调用点）

    /// D54 clause 3 + D64：写入之后（无论成败、无论有没有真的调过引擎）按**状态**同步选中。
    /// **绝不读任何 API 的返回值**：失败原因有五类，其中三类必须保留选中，一个 Bool 表达不了
    /// （spec D64 的全部理由）。
    ///
    /// 判据 = D64 原文那个析取式「清空 ⟺（**结构性**不含 **或** 存在性缺失）」，而
    /// `visibleDrawings(for: selectedPanel)` **不含该 id** 已经把两项一并覆盖（线被删了就哪个集合都不在）
    /// → 一个谓词表达完整语义，没有第二处可以写漏（codex plan-R5-F1）。
    /// ⚠️ **绝不能改用带 mapper 的几何判据**：`visibleDrawings` 无 mapper、**只判结构**，
    /// 几何性不可见的线仍在集合里 → 不会把 D63 退化成「一次惯性平移就把选中抖掉」（那正是
    /// D63 明确拒绝 codex 原处方的理由）。
    /// ⚠️ **不复用 `uniqueSelected`**：它额外要求「唯一」（`matches.count == 1`），而 D64 的判据
    /// 里没有这一项——「两条同 id」是坏状态（D66 引擎侧会 fail），不该被本函数顺手当成「不存在」
    /// 从而夺走用户的选中（spec N17 表格「id 非唯一」一行明写：选中原样保留）。故直接判 **membership**。
    private static func syncSelectionByState(engine: TrainingEngine) {
        guard let id = engine.drawingSession.selectedDrawingID,
              let panel = engine.drawingSession.selectedPanel else { return }
        let visible = RenderStateBuilder.visibleDrawingsWithLayers(
            engine: engine,
            panel: panel,
            tick: engine.tick.globalTickIndex,
            revealingHiddenOriginals: engine.drawingSession.revealingHiddenOriginals
        ).entries
        let match = visible.last { entry in
            guard entry.drawing.id == id else { return false }
            if engine.flow.mode == .review, let selectedLayer = engine.drawingSession.selectedLayer {
                return entry.layer == selectedLayer
            }
            return true
        }
        guard let entry = match else {
            engine.drawingSession.clearSelection()
            return
        }
        if engine.flow.mode == .review, entry.layer == .original {
            engine.drawingSession.clearSelectedNode()
            return
        }
        let drawing = entry.drawing
        if let idx = engine.drawingSession.selectedNodeIndex {
            let maxAnchors = DrawingToolRegistry.tools[drawing.toolType]?.requiredAnchors.upperBound ?? 0
            let consumed = min(drawing.anchors.count, max(0, maxAnchors))
            if !DrawingNodeGeometry.toolsWithNodes.contains(drawing.toolType) || idx < 0 || idx >= consumed {
                engine.drawingSession.clearSelectedNode()
            }
        }
    }

    /// 改选中线的样式。执行顺序（D65 明写，不得调换）：
    ///   ① D65 当前几何门（**在写入这一刻现算**）→ ② 仅当 `lineSubType` 真的变了才跑 D58 候选预检
    ///   → ③ 才调引擎（引擎自己再把 viewport 无关的六道门跑一遍）。
    @discardableResult
    static func applyStyle(_ style: DrawingDefaultStyle, engine: TrainingEngine) -> Bool {
        guard !nodeDragInFlight(engine: engine) else { return false }   // D135d
        defer { syncSelectionByState(engine: engine) }
        guard let id = engine.drawingSession.selectedDrawingID,
              let panel = engine.drawingSession.selectedPanel,
              let old = uniqueSelected(engine: engine) else { return false }
        guard canEditStyle(engine: engine) else { return false }                       // ①
        if style.lineSubType != old.lineSubType {                                      // ②
            // 候选对象**必须**用 `withStyle` 造（语义单点 D59），不许自己拼一个 DrawingObject。
            guard let candidate = old.withStyle(style),
                  let mapper = engine.drawingSession.viewportMapper(for: panel),
                  isDrawingVisible(candidate, mapper: mapper)
            else { return false }
        }
        return engine.updateDrawingStyle(id: id, style: style)                         // ③
    }

    // MARK: 变更意图路由（codex 整支 R3：本 PR 引入的回归修复）
    //
    // `DrawingStyleParams` 原来的写入路径从**视图渲染时捕获的快照**（`style` 参数）出发：
    //   `var next = style; mutate(&next); onChange(next)`。若两个控件在 SwiftUI 完成重渲染之前
    //   先后触发，第二次动作仍从**同一份旧快照**出发 → 把第一次的改动 revert 掉；选中线路径还会
    //   `drawingsRevision += 1` → 被 autosave 持久化，回退是真实丢数据。
    // `origin/main` 上的旧实现本来就是「动作发生那一刻，从活的单一真相现取 `session.defaultStyle`」，
    // PR-4 把派生值算好传进视图时，把「现取」这个性质丢了。这两个函数把它还回来：
    // `DrawingStyleParams` 只把**变更意图**（mutation 闭包）传上去，「现取 + 合并」在这里（host 可测）完成。

    /// §6.4 base ②：选中线**当前**的 5 个样式字段（无选中 / 不唯一 / 结构性不可见 → nil）。
    /// 与 `panelStyle` 的选择态分支**同源取值**（都经 `uniqueSelected` + `styleFields`），
    /// 但**语义不同**：那个回答「面板显示什么」，这个回答「改线时从哪儿起算」。
    /// 两者在画线态**刻意不同** —— 前者取默认、后者取线。
    private static func selectedLineStyle(engine: TrainingEngine) -> DrawingDefaultStyle? {
        guard let d = uniqueSelected(engine: engine) else { return nil }
        return styleFields(of: d)
    }

    /// D86：常驻面板的**唯一**写入入口。取代 applyStyleMutation / applyDefaultStyleMutation。
    /// ⚠️ **不是**三个分支都与被取代的旧函数逐字等价：
    ///    - 分支 ②（选择态+有选中）/ 分支 ③（选择态+无选中）与旧的 `applyStyleMutation` /
    ///      `applyDefaultStyleMutation` **逐字等价** —— 这是「可以安全删掉旧函数」这一结论的证据；
    ///    - 分支 ①（画线态）是 **D86 的新语义**，与旧行为**有意不同**：旧函数从未覆盖过画线态，
    ///      本分支把「改样式」在画线态下的含义从「只改选中线」改成「改本局默认 + best-effort
    ///      顺带套到线上」，且**必须**用两个独立的 base（见下方反例）——那两个旧函数成为孤儿是
    ///      因为分支 ②③ 吸收了它们，不是因为分支 ① 把它们泛化了。
    ///    ⚠️ **不得**把分支 ① 的 base 改回 `panelStyle(engine:)`：画线态下它 ≡ `defaultStyle`，
    ///       改回去就是把整份默认快照套到线上（§6.3 #0 的缺陷），
    ///       `lockedDivergenceIsNeverRetroactivelyApplied`（M15）那条五步档会红。
    ///
    /// ⚠️ **画线态把同一个 mutation 分别套到两个 base 上**（spec §6.3 #0），**不是**套一份默认快照。
    ///    反例（上一稿会真的发生）：画线 A（橙、粗细 1，自动选中）→ 锁定 A → 改颜色为紫
    ///    （默认变紫；`applyStyle` 被 `!d.locked` 拒 → A 仍是橙 ⇒ **默认与 A 已分叉**）→ 解锁 A
    ///    → 只改**粗细**为 3。若此刻把「默认的整份快照 {紫, 3}」套上去 ⇒ **A 的颜色被静默从橙改成紫**，
    ///    并经 `drawingsRevision` → autosave **落盘**。用户只碰了粗细，被改掉的却是他刚刚特意
    ///    锁起来保护过的颜色。
    ///    ⚠️ `applyStyle` 的入参是**完整的** `DrawingDefaultStyle`（D50 的 API 形状，本片不改），
    ///       所以「只改一项」**只能靠选对 base 来表达**。**base 选错就是这条缺陷本身。**
    ///
    /// ⚠️ 两个 base 都**现取**（动作发生这一刻的真值，不是视图渲染时的快照）——
    ///    **绝不能改成接收调用方传入的快照**，那正是 1b-i PR-4 整支 R3 修过的那个真丢数据回归
    ///    （两个控件在 SwiftUI 重渲染之前先后触发，第二次拿旧快照把第一次 revert 掉，
    ///    选中线路径还会经 `drawingsRevision` 被 autosave 持久化）。
    static func applyPanelStyleMutation(_ mutate: (inout DrawingDefaultStyle) -> Void,
                                        engine: TrainingEngine) {
        // 整支评审 Important 2：本函数返回 `Void`、没有 `@discardableResult`，G14 原来按那个标注
        // 挑函数 ⇒ 对本函数**完全不可见**。今天无害——拖动只可能发生在"选择态+有选中"（D135b/c
        // 构造性不变量），本函数三分支里只有那一支在拖动期间可达，而那一支只调 `applyStyle`（已有
        // W1 门）、不碰 `session.defaultStyle`（Task 7 Step 5 的实测结论，`NodeDragEditRouterGateTests
        // .applyPanelStyleMutationDuringDrag` 钉住，⛔ 本行不是因为那条结论错了才加的）。这里补的门
        // 是**另一件事**：让 G14 的集合等式真正覆盖"函数体内有引擎写入 API 字面调用"这整个定义域，
        // 不依赖"刚好只有一个可达分支、那个分支刚好已经被挡住"这种需要两步推理才看得出的性质。
        // D102（1b-ii 撤销 PR）：画线态的一次改样式是**两处写入**（本局默认 + 那条线）。
        // 包在作用域里，两处合并成**一条**撤销记录 —— undo / redo 一并回滚一并重做。
        // ⚠️ 必须包住**整个**函数体，不是只包 `.draw` 分支：将来任何人给别的分支补上
        //    「顺带写默认」的语义时，那一对不会静默拆成两条（守卫 U-G5 钉死这条邻接关系）。
        engine.performDrawingAction {
            // 整支评审 Important 2 的门放在**作用域内部**（⛔ 不是签名与作用域之间）：
            // U-G5 钉死「作用域必须**紧跟**签名」这条邻接关系，插在中间会撞红它。放在里面
            // 同样满足 G14（门仍在本函数体内），且拖动中这次调用退化成一个**空作用域** ——
            // 实测是真 no-op（`scope.delta == nil && !defaultChanged`，Task 11 评审核过）。
            guard !nodeDragInFlight(engine: engine) else { return }
        let session = engine.drawingSession
        if session.mode == .draw {
            // **顺序 load-bearing**：先写默认（主语义、必须成功），**再** best-effort 改线
            // （附带、可能被锁定 / 滑出屏幕 / 未来数据 / 工具未实现四类门拒）。反过来写会让
            // 「线改失败」在实现上很容易被顺手写成「整个操作失败」，而用户点了一下颜色却什么都没变。
            var d = session.defaultStyle                        // base ①：默认自己
            mutate(&d)
            session.setDefaultStyle(d)
            if let cur = selectedLineStyle(engine: engine) {    // base ②：那条线自己当前的 5 个样式字段
                var l = cur
                mutate(&l)
                // ⚠️ 返回值**刻意丢弃**且**不得**据它决定选中生命期（D64 原样成立：失败原因有五类，
                //    其中三类必须保留选中，一个 Bool 表达不了）。失败也**不回滚默认、不给任何反馈**
                //    （母 spec §3 逐字：灰只降饱和、绝不写任何解释文案）。
                _ = applyStyle(l, engine: engine)
            }
        } else if session.selectedDrawingID != nil {
            // 选择态 + 有选中：只改那一条，**不回写默认**（D49 的核心价值，原样保留）。
            // base 取 `panelStyle` —— 选择态下它与 `selectedLineStyle` 同源，且这一支与被本函数
            // 取代的 `applyStyleMutation` **逐字等价**（严格泛化的证据）。
            var l = panelStyle(engine: engine)
            mutate(&l)
            _ = applyStyle(l, engine: engine)
        } else {
            // 选择态 + 无选中：改「下一条线的默认」。与被取代的 `applyDefaultStyleMutation` 逐字等价。
            var d = session.defaultStyle
            mutate(&d)
            session.setDefaultStyle(d)
        }
        }
    }

    // MARK: P3 文字样式与输入路由（D187 / D188 / Q1）

    private static func textStyleFields(of d: DrawingObject) -> DrawingTextDefaultStyle {
        DrawingTextDefaultStyle(
            fontSize: DrawingTextDefaultStyle.uiFontSizeRange.contains(d.fontSize)
                ? d.fontSize : d.fontSize,
            textColorToken: d.textColorToken,
            textForm: d.textForm
        )
    }

    static func panelTextStyle(engine: TrainingEngine) -> DrawingTextDefaultStyle {
        guard engine.drawingSession.mode == .select,
              let selected = uniqueSelected(engine: engine),
              selected.toolType == .text else {
            return engine.drawingSession.textDefaultStyle
        }
        return textStyleFields(of: selected)
    }

    @discardableResult
    static func applyTextStyle(_ style: DrawingTextDefaultStyle, engine: TrainingEngine) -> Bool {
        guard !nodeDragInFlight(engine: engine) else { return false }
        defer { syncSelectionByState(engine: engine) }
        guard let id = engine.drawingSession.selectedDrawingID,
              let panel = engine.drawingSession.selectedPanel,
              let old = uniqueSelected(engine: engine),
              old.toolType == .text else { return false }
        guard canEditStyle(engine: engine) else { return false }

        let targetTail: DrawingAnchor?
        if style.textForm == .plain {
            targetTail = old.tailAnchor
        } else if let existing = old.tailAnchor {
            targetTail = existing
        } else {
            guard let mapper = engine.drawingSession.viewportMapper(for: panel),
                  let base = old.anchors.first else { return false }
            targetTail = TextTool.defaultTailAnchor(from: base, mapper: mapper)
        }
        return engine.updateDrawingTextStyle(
            id: id,
            fontSize: style.fontSize,
            textColorToken: style.textColorToken,
            textForm: style.textForm,
            tailAnchor: targetTail
        )
    }

    static func applyPanelTextStyleMutation(_ mutate: (inout DrawingTextDefaultStyle) -> Void, engine: TrainingEngine) { engine.performDrawingAction {
        guard !nodeDragInFlight(engine: engine) else { return }
        let session = engine.drawingSession
        if session.mode == .draw {
            var d = session.textDefaultStyle
            mutate(&d)
            session.setTextDefaultStyle(d)
            if let cur = uniqueSelected(engine: engine), cur.toolType == .text {
                var target = textStyleFields(of: cur)
                mutate(&target)
                _ = applyTextStyle(target, engine: engine)
            }
        } else if session.selectedDrawingID != nil {
            var target = panelTextStyle(engine: engine)
            mutate(&target)
            _ = applyTextStyle(target, engine: engine)
        } else {
            var d = session.textDefaultStyle
            mutate(&d)
            session.setTextDefaultStyle(d)
        }
    } }

    /// P3（Q1 / D188 / D191）：定稿或取消当前活跃文字编辑会话（创建与重编辑共用的唯一提交/回退收口）。
    /// - Parameter keepEditingBarOpen: 收起键盘时传 `true`，非空草稿提交/更新后保留底栏安静输入条以便继续拖移气泡/尾巴或二次改字。
    @discardableResult
    static func commitOrCancelTextEdit(engine: TrainingEngine, keepEditingBarOpen: Bool = false) -> Bool {
        guard !nodeDragInFlight(engine: engine) else { return false }
        let session = engine.drawingSession
        guard let edit = session.activeTextEdit else { return false }
        let trimmed = edit.draftText.trimmingCharacters(in: .whitespacesAndNewlines)
        if keepEditingBarOpen {
            guard !edit.isKeyboardFocused else { return false }
            guard !trimmed.isEmpty else { return false }
        } else {
            session.clearTextEdit()
        }
        guard let mapper = session.viewportMapper(for: edit.panel) else { return false }

        switch edit.kind {
        case .creating(let anchor, let tailAnchor, let style):
            guard !trimmed.isEmpty else {
                session.clearSelection()
                return false
            }
            if keepEditingBarOpen {
                session.clearTextEdit()
            }
            let effectiveTail = (style.textForm == .plain) ? nil : tailAnchor
            let staged = DrawingObject(
                toolType: .text,
                anchors: [anchor],
                isExtended: false,
                panelPosition: edit.panel == .upper ? 0 : 1,
                revealTick: 0,
                period: anchor.period,
                colorToken: style.textColorToken,
                text: edit.draftText,
                fontSize: style.fontSize,
                textColorToken: style.textColorToken,
                textForm: style.textForm,
                tailAnchor: effectiveTail
            )
            let beforeCount = (engine.flow.mode == .review ? engine.reviewDrawings : engine.drawings).count
            session.stageTextCreation(staged)
            commitPendingAndSelect(panel: edit.panel, mapper: mapper, engine: engine)
            let currentDrawings = (engine.flow.mode == .review ? engine.reviewDrawings : engine.drawings)
            let committed = currentDrawings.count == beforeCount + 1
            if keepEditingBarOpen, committed,
               let saved = currentDrawings.last, saved.toolType == .text {
                session.beginTextEditing(drawing: saved, panel: edit.panel, keyboardFocused: false)
            }
            return committed

        case .editing(let drawingID, let originalText):
            guard !isReadOnlySelection(engine: engine) else { return false }
            guard !trimmed.isEmpty, edit.draftText != originalText else { return false }
            let updated = engine.updateDrawingText(id: drawingID, text: edit.draftText)
            let currentDrawings = (engine.flow.mode == .review ? engine.reviewDrawings : engine.drawings)
            if keepEditingBarOpen, updated,
               let fresh = currentDrawings.last(where: { $0.id == drawingID && $0.toolType == .text }) {
                session.beginTextEditing(drawing: fresh, panel: edit.panel, keyboardFocused: false)
            }
            return updated
        }
    }

    // MARK: D83 / D84 / D85 提交路由（自动选中 spec §3 / §4 / §5）

    /// **外层 = 生产入口**：从 pending 锚提交一条新线，并按状态决定选中处置。
    ///
    /// 覆盖 D83 分支 1 与分支 2 的**全部六条出口**（spec §3.1 那张表）—— 这就是它必须从
    /// `commitPending` 开始、而不是从 `routeDrawingCommit` 开始的全部理由（spec §3.4）：
    /// 出口 a / b / c 在改动前是 `ChartContainerView` 里的 `return`，在 `routeDrawingCommit`
    /// **之前**就退出了，于是最主要的两条被拒路径**永远不会清空选中**，D37 那个陷阱原样复现。
    /// ⚠️ **错误的修法（明令禁止，spec §3.4）**：在 `ChartContainerView` 的两处 `guard … else { return }`
    ///    里各补一句 `clearSelection()` —— 那会把分支 2 的判据散进三个地方，其中两处在 UIKit-gated
    ///    文件里（host 上根本不编译），且「三处保持一致」没有任何机制保证。
    ///
    /// `commitPending` 与 `routeDrawingCommit` 在 `Sources/` 里的**唯一**调用点（源码守卫 G1 / G1b）。
    /// ⚠️ 本函数自己不调任何引擎写入 API（`session.commitPending`/`clearSelection` 都不是），
    ///    不在 G14 新定义域里；它经**唯一**调用点 `routeAndSelect` 转调写入 API，而那边已经
    ///    补了门（见其头注）——拖动中真正的写入发生在那里，这里不需要再挡一次。
    static func commitPendingAndSelect(panel: PanelId, mapper: CoordinateMapper, engine: TrainingEngine) {
        let session = engine.drawingSession

        // ① 出口 a（多锚 period 不一致）/ 出口 b（`withStyle` 语义闸拒，如水平线的 `.segment`）。
        //    判据与顺序**一字承接**改动前 `ChartContainerView` 的那道门 —— 本片只是给它补一句
        //    `clearSelection()` 并搬了位置，**不新增、不放宽、不重排任何落库门**（spec §5.1 约束 3）。
        guard let committed = session.commitPending(panelPosition: panel == .upper ? 0 : 1) else {
            session.clearSelection()                       // 变异 M13 守这一句
            return
        }

        // ② 出口 c（射线锚点越主图右缘 → `lineXRange` 返 nil）。承接改动前那道「不可见画线不落库」的门。
        //    ⚠️ 用的是**调用方传进来的 `mapper`**，**不是** `session.viewportMapper(for: panel)`
        //       （spec §5.1 约束 2）：改动前那道门用的就是本次 tap 现算的 mapper；换成 session 里
        //       发布的那一份会在「本面板无 candles」时变成 fail-closed —— 那是对**既有落库门**的
        //       行为改动，不属本片范围。**不得顺手"改进"**。
        guard isDrawingVisible(committed, mapper: mapper) else {
            session.clearSelection()                       // 变异 M14 守这一句（= codex spec-R1 那条 high）
            return
        }

        // ⚠️ ① / ② 的 `clearSelection()` 在 D84 复盘门（内层第 ⑤ 步）**之前**，这是有意的
        //    （spec §5.1 约束 1）：那道门管的是复盘**不得获得**选中能力，而「清空」从不授予任何能力
        //    —— 无论哪个模式，一次被拒的提交都不该留下陈旧选中。**不得**把第 ⑤ 步提前去包住 ① / ②。
        routeAndSelect(committed, panel: panel, engine: engine)
    }

    /// **内层**：落库与选中处置（六步流程的 ③④⑤⑥）。**接收一个已经造好的 `DrawingObject`**。
    ///
    /// 这个缝不是为测试硬开的口子，它就是「造对象」与「落库 + 定选中」两件事的自然分界；
    /// 但它顺带让四条变异**可构造**（spec §5.1）—— 外层的 `commitPending` 内部经
    /// `DrawingObject.init` 生成**全新 UUID**，测试无从预知 id，经外层根本写不出 id 碰撞档。
    ///
    /// ⚠️ **六步顺序是 load-bearing 的，一步都不许换位**（每一步的换位后果见各自行内注）。
    /// ⚠️ 生产路径上**只有外层 `commitPendingAndSelect` 一个调用点**（源码守卫 G6）——
    ///    拆内外两层**不得**变成两个生产入口。
    static func routeAndSelect(_ committed: DrawingObject, panel: PanelId, engine: TrainingEngine) {
        // 整支评审 Important 2（同 `applyPanelStyleMutation` 头注）：本函数返回 `Void`，G14 按
        // `@discardableResult` 挑函数时对它不可见，而它确实调了引擎写入 API（`routeDrawingCommit`）。
        // 今天无害——生产路径上只能从 `.draw` 模式的提交流程到达，拖动要求 `.select`+有选中，
        // 两者由 `setMode`/`clearSelection` 的构造性不变量互斥——但补这道门让 G14 的集合等式
        // 真正覆盖整个写入面，不依赖"调用方永远先经过 `.draw` 模式检查"这条隐式前提。
        guard !nodeDragInFlight(engine: engine) else { return }
        // ③ 提交**前**的存在性快照。**必须在 ④ 之前求值**：挪到 ④ 之后恒为 true
        //    → 第 ⑥ 步的合取项 ① 恒假 → 自动选中整体失效（变异 M5c）。
        let wasPresent = (engine.flow.mode == .review ? engine.reviewDrawings : engine.drawings)
            .contains { $0.id == committed.id }

        // ④ 落库：训练/回放写 drawings，复盘写 reviewDrawings。
        engine.routeDrawingCommit(committed)

        let targetLayer: DrawingLayer = (engine.flow.mode == .review) ? .review : .original
        let visible = RenderStateBuilder.visibleDrawingsWithLayers(
            engine: engine,
            panel: panel,
            tick: engine.tick.globalTickIndex,
            revealingHiddenOriginals: engine.drawingSession.revealingHiddenOriginals
        ).entries
        if !wasPresent && visible.contains(where: { $0.drawing.id == committed.id && $0.layer == targetLayer }) {
            engine.drawingSession.setCommittedSelection(id: committed.id, panel: panel, layer: targetLayer)
        } else {
            engine.drawingSession.clearSelection()          // 出口 d / e / f
        }
    }

    /// 删除选中线。**唯一合法调用点是确认框「删除」按钮的 action**——几何必须在**确认那一刻**
    /// 重算（`canDelete` 内部现算），只在点 🗑 那一刻判是时序 bug（D65 R13-F1 / N19e）。
    @discardableResult
    static func deleteSelected(engine: TrainingEngine) -> Bool {
        guard !nodeDragInFlight(engine: engine) else { return false }   // D135d
        defer { syncSelectionByState(engine: engine) }
        guard let id = engine.drawingSession.selectedDrawingID else { return false }
        guard canDelete(engine: engine) else { return false }
        return engine.deleteDrawing(id: id)
    }

    // MARK: 锁定（1b-ii PR-1，D71）—— 形状镜像上面的删除三件套

    /// 「锁定可用」的**非几何分量**。
    /// ⚠️ 与 `deletableIgnoringGeometry` 只差一处：**没有** `!d.locked` 分量。
    /// 这不是笔误 —— 锁定线**必须仍能被选中并解锁**（spec §7.1 逐字），带上那道门就永远解不开。
    private static func lockableIgnoringGeometry(engine: TrainingEngine) -> Bool {
        guard !isReadOnlySelection(engine: engine),
              let entry = uniqueSelectedEntry(engine: engine) else { return false }
        if engine.flow.mode == .review, entry.layer != .review { return false }
        return idIsGloballyUnique(engine: engine, id: entry.drawing.id)
    }

    // MARK: P5 复盘底栏权限、单条隐藏/显示与批量视图覆盖（D213）

    /// 底栏 `[类型]` 键可用性：复盘选中 `.original` 只读原训练线时禁用；未选中或选中 `.review` 时可用。
    static func typeButtonEnabled(engine: TrainingEngine) -> Bool {
        !nodeDragInFlight(engine: engine) && !isReadOnlySelection(engine: engine)
    }

    /// 复盘底栏第 6 键短按（「隐藏 / 显示」）可用性：仅复盘模式选中 `.original` 原训练线时可用。
    static func hideButtonEnabled(engine: TrainingEngine) -> Bool {
        !nodeDragInFlight(engine: engine)
            && engine.flow.mode == .review
            && engine.drawingSession.selectedLayer == .original
            && uniqueSelectedEntry(engine: engine)?.layer == .original
    }

    /// 复盘底栏第 6 键图标/无障碍标签是否显示「显示」（当且仅当选中的原训练线目前处于 `loadedReviewHiddenIds` 中）。
    static func hideButtonShowsUnhide(engine: TrainingEngine) -> Bool {
        guard engine.flow.mode == .review,
              let entry = uniqueSelectedEntry(engine: engine),
              entry.layer == .original else { return false }
        return engine.loadedReviewHiddenIds.contains(entry.drawing.id)
    }

    /// 复盘底栏第 6 键长按菜单总可用性：复盘画线激活且非拖动中即随时可用。
    static func bulkHideMenuEnabled(engine: TrainingEngine) -> Bool {
        !nodeDragInFlight(engine: engine)
            && engine.flow.mode == .review
            && engine.drawingSession.drawingModeActive
    }

    /// 复盘底栏第 6 键长按菜单「隐藏全部原线」可用性：存在至少一条未隐藏的非空 ID 原训练线时可用。
    static func hideAllOriginalsEnabled(engine: TrainingEngine) -> Bool {
        guard !nodeDragInFlight(engine: engine),
              engine.flow.mode == .review,
              engine.drawingSession.drawingModeActive else { return false }
        let hidden = Set(engine.loadedReviewHiddenIds)
        return engine.drawings.contains { !$0.id.isEmpty && !hidden.contains($0.id) }
    }

    /// 复盘底栏第 6 键长按菜单「恢复全部原线」可用性：当前至少存在一条已隐藏原训练线时可用。
    static func restoreAllOriginalsEnabled(engine: TrainingEngine) -> Bool {
        !nodeDragInFlight(engine: engine)
            && engine.flow.mode == .review
            && engine.drawingSession.drawingModeActive
            && !engine.loadedReviewHiddenIds.isEmpty
    }

    /// 复盘底栏第 6 键长按菜单「显示已隐藏虚影」可用性：当前存在已隐藏原训练线，或已处于虚影开启态（允许手动关闭）时可用。
    static func revealHiddenOriginalsEnabled(engine: TrainingEngine) -> Bool {
        !nodeDragInFlight(engine: engine)
            && engine.flow.mode == .review
            && engine.drawingSession.drawingModeActive
            && (!engine.loadedReviewHiddenIds.isEmpty || engine.drawingSession.revealingHiddenOriginals)
    }

    /// 单条切换当前选中原训练线的持久隐藏态（写入 `loadedReviewHiddenIds` 并进单步撤销栈 + revision autosave）。
    @discardableResult
    static func toggleHideSelectedOriginal(engine: TrainingEngine) -> Bool {
        guard !nodeDragInFlight(engine: engine) else { return false }
        defer { syncSelectionByState(engine: engine) }
        guard hideButtonEnabled(engine: engine),
              let entry = uniqueSelectedEntry(engine: engine),
              entry.layer == .original else { return false }
        let shouldHide = !engine.loadedReviewHiddenIds.contains(entry.drawing.id)
        return engine.setReviewOriginalHidden(entry.drawing.id, hidden: shouldHide, recordUndo: true)
    }

    /// 持久隐藏本局全周期原训练线（写入 `loadedReviewHiddenIds` + 单步撤销栈 + 自动关闭虚影透视）。
    @discardableResult
    static func hideAllReviewOriginals(engine: TrainingEngine) -> Bool {
        guard !nodeDragInFlight(engine: engine) else { return false }
        defer { syncSelectionByState(engine: engine) }
        guard hideAllOriginalsEnabled(engine: engine) else { return false }
        let changed = engine.setAllReviewOriginalsHidden(true, recordUndo: true)
        if changed {
            engine.drawingSession.setRevealingHiddenOriginals(false)
        }
        return changed
    }

    /// 持久恢复本局全部已隐藏原训练线（清空 `loadedReviewHiddenIds` + 单步撤销栈 + 自动关闭虚影透视）。
    @discardableResult
    static func restoreAllReviewOriginals(engine: TrainingEngine) -> Bool {
        guard !nodeDragInFlight(engine: engine) else { return false }
        defer { syncSelectionByState(engine: engine) }
        guard restoreAllOriginalsEnabled(engine: engine) else { return false }
        let changed = engine.setAllReviewOriginalsHidden(false, recordUndo: true)
        if changed {
            engine.drawingSession.setRevealingHiddenOriginals(false)
        }
        return changed
    }

    /// 切换「显示已隐藏虚影」UI-only 临时视图覆盖，并立即同步清理可能成为孤儿的原线选中。
    static func setRevealingHiddenOriginals(_ revealing: Bool, engine: TrainingEngine) {
        guard !nodeDragInFlight(engine: engine),
              engine.flow.mode == .review else { return }
        if revealing {
            guard engine.drawingSession.drawingModeActive,
                  !engine.loadedReviewHiddenIds.isEmpty else { return }
        }
        engine.drawingSession.setRevealingHiddenOriginals(revealing)
        syncSelectionByState(engine: engine)
    }

    /// **路由用**（唯一的门）：几何现算。
    static func canToggleLock(engine: TrainingEngine) -> Bool {
        lockableIgnoringGeometry(engine: engine) && selectionGeometryVisible(engine: engine)
    }

    /// **UI 用**：🔒 是否可用。几何读 observable 提示（理由同 `deleteButtonEnabled`）。
    static func lockButtonEnabled(engine: TrainingEngine) -> Bool {
        !nodeDragInFlight(engine: engine)                              // D135d
            && lockableIgnoringGeometry(engine: engine)
            && engine.drawingSession.selectionGeometryVisible
    }

    /// **UI 用**：🔒 图标该显示闭锁还是开锁 —— 只反映选中线的 `locked`，无选中取开锁（中性态）。
    static func lockIsOn(engine: TrainingEngine) -> Bool {
        uniqueSelected(engine: engine)?.locked ?? false
    }

    /// 切换选中线的锁定态。`setDrawingLocked` 在 `Sources/` 里的**唯一**调用点。
    @discardableResult
    static func toggleLockSelected(engine: TrainingEngine) -> Bool {
        guard !nodeDragInFlight(engine: engine) else { return false }   // D135d
        defer { syncSelectionByState(engine: engine) }
        guard let id = engine.drawingSession.selectedDrawingID,
              let current = uniqueSelected(engine: engine) else { return false }
        guard canToggleLock(engine: engine) else { return false }
        return engine.setDrawingLocked(id: id, locked: !current.locked)
    }

    // MARK: P4.1 局内画线设置（D197 / D198 / D199）

    /// 画线模式激活且非拖动中即随时可打开底栏设置，不受选中线与🔒禁灰态限制。
    static func drawingSettingsEnabled(engine: TrainingEngine) -> Bool {
        !nodeDragInFlight(engine: engine) && engine.drawingSession.drawingModeActive
    }

    /// 切换局内 K 线价位磁吸总开关；G14 要求函数体内字面含 `nodeDragInFlight(` 与 `session.setSnapEnabled(`。
    @discardableResult
    static func setSnapEnabled(_ enabled: Bool, engine: TrainingEngine) -> Bool {
        guard !nodeDragInFlight(engine: engine),
              engine.drawingSession.drawingModeActive else { return false }
        let session = engine.drawingSession
        session.setSnapEnabled(enabled)
        return true
    }

    /// 设置局内 OHLC 价位磁吸开关组合；G14 要求函数体内字面含 `nodeDragInFlight(` 与 `session.setSnapTargets(`。
    @discardableResult
    static func setSnapTargets(_ targets: DrawingSnapTargets, engine: TrainingEngine) -> Bool {
        guard !nodeDragInFlight(engine: engine),
              engine.drawingSession.drawingModeActive else { return false }
        let session = engine.drawingSession
        session.setSnapTargets(targets)
        return true
    }

    /// 设置局内放大镜倍率；G14 要求函数体内字面含 `nodeDragInFlight(` 与 `session.setLoupeMagnification(`。
    @discardableResult
    static func setLoupeMagnification(_ magnification: CGFloat, engine: TrainingEngine) -> Bool {
        guard !nodeDragInFlight(engine: engine),
              engine.drawingSession.drawingModeActive else { return false }
        let session = engine.drawingSession
        session.setLoupeMagnification(magnification)
        return true
    }

    /// A1.5 切换局内连续画线开关；G14 要求函数体内字面含 `nodeDragInFlight(` 与 `session.setContinuousDrawingEnabled(`。
    @discardableResult
    static func setContinuousDrawingEnabled(_ enabled: Bool, engine: TrainingEngine) -> Bool {
        guard !nodeDragInFlight(engine: engine),
              engine.drawingSession.drawingModeActive else { return false }
        let session = engine.drawingSession
        session.setContinuousDrawingEnabled(enabled)
        return true
    }

    // MARK: 撤销 / 前进（1b-ii 撤销 PR，D76 / D77 / D78）—— 形状同上面的删除 / 锁定三件套

    /// ④↩。`undoDrawing` 在 `Sources/` 里的**唯一**调用点（守卫 U-G6）。
    /// `defer` 里的选中态同步是 D77 表格四行的**全部**实现 ——
    /// 判据「选中 id 不在 `visibleDrawings` 里就清空」已经把四行覆盖完，**不新写第二套**（D64）。
    /// ⚠️ **不得**复用 `commitPendingAndSelect`、也不得建立任何选中：
    ///    恢复回来的线**不自动选中**（与 D37 一致，自动选中 spec §10.1 第 2 条明令）。
    @discardableResult
    static func undo(engine: TrainingEngine) -> Bool {
        guard !nodeDragInFlight(engine: engine) else { return false }   // D135d
        defer { syncSelectionByState(engine: engine) }
        let ok = engine.undoDrawing()
        if ok { engine.drawingSession.clearSelectedNode() }
        return ok
    }

    /// ⑤↪。同上。
    @discardableResult
    static func redo(engine: TrainingEngine) -> Bool {
        guard !nodeDragInFlight(engine: engine) else { return false }   // D135d
        defer { syncSelectionByState(engine: engine) }
        let ok = engine.redoDrawing()
        if ok { engine.drawingSession.clearSelectedNode() }
        return ok
    }

    /// **UI 用**：④↩ 是否可用（D78）。
    /// ⚠️ **刻意不含 `selectionGeometryVisible`、也不含任何选中分量** —— 这是本片唯一
    ///    **不**共享几何判据的底栏键。撤销是**会话级**操作：不需要选中任何线，也不需要那条线
    ///    此刻看得见。**后人不要"顺手统一"成和 🔒/🗑 一样的形状**（D78 逐字）。
    static func undoButtonEnabled(engine: TrainingEngine) -> Bool {
        !nodeDragInFlight(engine: engine) && engine.canUndoDrawing   // D135d
    }

    /// **UI 用**：⑤↪ 是否可用（D78）。理由同上，刻意不对称。
    static func redoButtonEnabled(engine: TrainingEngine) -> Bool {
        !nodeDragInFlight(engine: engine) && engine.canRedoDrawing   // D135d
    }

    // MARK: 折线画制草稿与锚点级独立撤销栈（P1c-6，Q4/Q5/D159）

    /// UI 与路由共享：是否处于折线 4 键画制底栏态（含 Q4 回退至 0 锚点的草稿存活期）。
    static func isPolylineDraftBarActive(engine: TrainingEngine) -> Bool {
        let s = engine.drawingSession
        return s.drawingModeActive && s.mode == .draw && s.activeDrawingTool == .polyline && s.isPolylineDraftActive
    }

    static func canCancelPolylineDraft(engine: TrainingEngine) -> Bool {
        !nodeDragInFlight(engine: engine) && isPolylineDraftBarActive(engine: engine)
    }

    /// Q5=2A：至少 2 个已落锚点才允许点击「完成划线」。
    static func canFinishPolylineDraft(engine: TrainingEngine) -> Bool {
        !nodeDragInFlight(engine: engine)
            && isPolylineDraftBarActive(engine: engine)
            && engine.drawingSession.pendingAnchors.count >= 2
    }

    static func hasUnfinishedDraft(engine: TrainingEngine) -> Bool {
        let s = engine.drawingSession
        return s.drawingModeActive && (s.isPolylineDraftActive || !s.pendingAnchors.isEmpty)
    }

    static func canFinishUnfinishedDraftForPeriodSwitch(engine: TrainingEngine) -> Bool {
        canFinishPolylineDraft(engine: engine)
    }

    static func canUndoPolylineAnchor(engine: TrainingEngine) -> Bool {
        !nodeDragInFlight(engine: engine)
            && isPolylineDraftBarActive(engine: engine)
            && engine.drawingSession.canUndoPolylineDraftStep
    }

    static func canRedoPolylineAnchor(engine: TrainingEngine) -> Bool {
        !nodeDragInFlight(engine: engine)
            && isPolylineDraftBarActive(engine: engine)
            && engine.drawingSession.canRedoPolylineDraftStep
    }

    /// 取消划线：清 pending 与前进栈，退回常规底栏并保留 `.polyline` `.draw` 态。
    static func cancelPolylineDraft(engine: TrainingEngine) {
        guard canCancelPolylineDraft(engine: engine) else { return }
        engine.drawingSession.discardPendingAnchors()
    }

    /// 完成划线：Q5=2A `< 2` 锚 fail-closed 返回 `false` 并保留既有首锚；`>= 2` 锚经统一 `commitPendingAndSelect` 提交与可见性门控。
    @discardableResult
    static func finishPolylineDraft(engine: TrainingEngine) -> Bool {
        guard canFinishPolylineDraft(engine: engine) else { return false }
        let s = engine.drawingSession
        guard let panel = s.pendingAnchorPanel, let mapper = s.viewportMapper(for: panel) else {
            s.discardPendingAnchors()
            s.clearSelection()
            return false
        }
        let beforeReviewCount = engine.reviewDrawings.count
        let beforeRevision = engine.drawingsRevision
        commitPendingAndSelect(panel: panel, mapper: mapper, engine: engine)
        return engine.flow.mode == .review
            ? engine.reviewDrawings.count > beforeReviewCount
            : engine.drawingsRevision != beforeRevision
    }

    /// 回退（锚点级独立撤销栈）。
    @discardableResult
    static func undoPolylineAnchor(engine: TrainingEngine) -> Bool {
        guard canUndoPolylineAnchor(engine: engine) else { return false }
        return engine.drawingSession.undoPendingAnchor()
    }

    /// 前进（锚点级独立重做栈）。
    @discardableResult
    static func redoPolylineAnchor(engine: TrainingEngine) -> Bool {
        guard canRedoPolylineAnchor(engine: engine) else { return false }
        return engine.drawingSession.redoPendingAnchor()
    }

    // MARK: 节点选中态与折线删单节点（P1c-6，Q20/Q21/3A/N7–N10）

    /// `.select` 模式点击处理（G5 唯一 `setSelection(id:` 调用点）：
    /// ① 若当前已在本面板选中一条折线且点中其真实节点 → 置 `selectedNodeIndex`；
    /// ② 否则按全局 `DrawingHitTester.firstHit` 命中画线：命中同一条仅清节点选中态，命中他线切线（附清节点选中态），未命中清空全部选中。
    static func handleSelectTap(
        point: CGPoint,
        panel: PanelId,
        mapper: CoordinateMapper,
        engine: TrainingEngine,
        hitRadius: CGFloat = DrawingNodeGeometry.hitRadius
    ) {
        guard !nodeDragInFlight(engine: engine) else { return }
        let session = engine.drawingSession
        guard session.drawingModeActive, session.mode == .select else { return }

        if session.selectedPanel == panel,
           !isReadOnlySelection(engine: engine),
           let selected = uniqueSelected(engine: engine),
           DrawingNodeGeometry.toolsWithNodes.contains(selected.toolType),
           let tool = DrawingToolRegistry.tools[selected.toolType],
           let nodeIdx = DrawingNodeGeometry.hitTestNode(
               point: point,
               drawing: selected,
               mapper: mapper,
               isVisible: tool.isVisible(drawing: selected, mapper: mapper),
               maxAnchors: tool.requiredAnchors.upperBound,
               hitRadius: hitRadius
           ) {
            session.setSelectedNodeIndex(nodeIdx)
            return
        }

        let ordered = RenderStateBuilder.visibleDrawingsWithLayers(
            engine: engine,
            panel: panel,
            tick: engine.tick.globalTickIndex,
            revealingHiddenOriginals: session.revealingHiddenOriginals
        ).entries
        if let hit = DrawingHitTester.firstHitLayered(in: ordered, point: point, mapper: mapper,
                                                      tools: DrawingToolRegistry.tools) {
            let isSame = session.selectedDrawingID == hit.drawing.id
                && session.selectedPanel == panel
                && (engine.flow.mode != .review || session.selectedLayer == hit.layer)
            let canEditText = hit.drawing.toolType == .text && !hit.drawing.locked
                && !(engine.flow.mode == .review && hit.layer == .original)
            if isSame {
                session.clearSelectedNode()
                if canEditText {
                    session.beginTextEditing(drawing: hit.drawing, panel: panel, keyboardFocused: false)
                } else {
                    session.clearTextEdit()
                }
            } else {
                session.setSelection(id: hit.drawing.id, panel: panel, layer: hit.layer)
                if canEditText {
                    session.beginTextEditing(drawing: hit.drawing, panel: panel, keyboardFocused: false)
                }
            }
        } else {
            session.clearSelection()
        }
    }

    private static func singleNodeDeletableIgnoringGeometry(engine: TrainingEngine) -> Bool {
        guard editableIgnoringGeometry(engine: engine),
              let d = uniqueSelected(engine: engine),
              d.toolType == .polyline,
              d.anchors.count > 2,
              let idx = engine.drawingSession.selectedNodeIndex,
              d.anchors.indices.contains(idx) else { return false }
        return true
    }

    /// **UI 用**：点 🗑 时是否应弹出「删单节点 / 删整条 / 取消」三选一对话框（3A：`anchors.count <= 2` 返 `false` 回落普通删除框）。
    static func shouldOfferSingleNodeDelete(engine: TrainingEngine) -> Bool {
        deleteButtonEnabled(engine: engine) && singleNodeDeletableIgnoringGeometry(engine: engine)
    }

    /// **路由用**：删除选中节点前置门（现算几何 + 非几何 + 3A 锚数门）。
    static func canDeleteSelectedNode(engine: TrainingEngine) -> Bool {
        canDelete(engine: engine) && singleNodeDeletableIgnoringGeometry(engine: engine)
    }

    /// 删除当前选中的单个折线节点（N7–N10 / N9b / 3A）：
    /// 先以去点后的候选对象校验 `isDrawingVisible`，防 `[A, B, A]` 删 B 后退化为不可见 `[A, A]`。
    @discardableResult
    static func deleteSelectedNode(engine: TrainingEngine) -> Bool {
        guard !nodeDragInFlight(engine: engine) else { return false }
        defer { syncSelectionByState(engine: engine) }
        guard canDeleteSelectedNode(engine: engine),
              let old = uniqueSelected(engine: engine),
              let idx = engine.drawingSession.selectedNodeIndex,
              let panel = engine.drawingSession.selectedPanel,
              let mapper = engine.drawingSession.viewportMapper(for: panel) else { return false }

        var remaining = old.anchors
        remaining.remove(at: idx)
        let candidate = DrawingObject(
            id: old.id, toolType: old.toolType, anchors: remaining,
            isExtended: old.isExtended, panelPosition: old.panelPosition,
            revealTick: old.revealTick, period: old.period,
            lineSubType: old.lineSubType, lineStyle: old.lineStyle,
            thickness: old.thickness, colorToken: old.colorToken,
            labelMode: old.labelMode, locked: old.locked,
            text: old.text, fontSize: old.fontSize,
            textColorToken: old.textColorToken, textForm: old.textForm,
            tailAnchor: old.tailAnchor
        )
        guard isDrawingVisible(candidate, mapper: mapper) else { return false }
        let ok = engine.removeDrawingAnchor(id: old.id, anchorIndex: idx)
        if ok { engine.drawingSession.clearSelectedNode() }
        return ok
    }
}
