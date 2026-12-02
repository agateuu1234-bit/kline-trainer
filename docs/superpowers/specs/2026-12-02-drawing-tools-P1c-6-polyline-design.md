# 划线工具扩充 · P1c 第 6 片 spec：折线 `PolylineTool` + 临时 4 键 + 锚点级撤销 + 节点选中态 + 删单节点

- **上游母 spec**：[`docs/superpowers/specs/2026-07-04-drawing-tools-expansion-design.md`](./2026-07-04-drawing-tools-expansion-design.md)（D1–D22；§3.1、§5.4、§6、§7）
- **上游 P1c 拆分补充**：[`docs/superpowers/specs/2026-08-25-drawing-tools-P1c-split-addendum.md`](./2026-08-25-drawing-tools-P1c-split-addendum.md)（D104–D111；§7 第 6 片、§8 三组举证）
- **上游 P1c-4 趋势线 spec**：[`docs/superpowers/specs/2026-11-27-drawing-tools-P1c-4-trendline-design.md`](./2026-11-27-drawing-tools-P1c-4-trendline-design.md)（D145–D156；§7.1 Catalyst 基线规则、§7.2 对第 6 片的交接 Q4/Q5/Q14/Q20/Q21）
- **直接前序 · P1c-5 通道线与箱体 plan**：[`docs/superpowers/plans/2026-12-01-drawing-p1c-5-channel-rect.md`](../plans/2026-12-01-drawing-p1c-5-channel-rect.md)（已随 PR #217 合入 `origin/main`）
- **可视化参考稿**：[`docs/superpowers/mockups/2026-07-03-drawing-tools-expansion.html`](../mockups/2026-07-03-drawing-tools-expansion.html)（折线选中态 `:1603-1636`、样式面板 `:812`、临时 4 键底栏 `:2147-2179`、删除三选一弹窗 `:2196-2207`；⛔ 按 D106 忽略 `:2165`/`:2178` 橡皮筋虚线，按 D107 忽略 `.anchorSel` 蓝外圈）
- **本 spec 新增决策编号：D157–D166。**

**基线**：`origin/main` @ `4750fdca`（2026-12-02，包含 P1c-5 PR #217 `f0bf121f` 与 QMT 4b S4b PR #219），工作分支 `drawing/p1c-6-polyline`。
`CONTRACT_VERSION = "1.15"`，`PRAGMA user_version = 8`，Catalyst 基线：总数 **2085**（`.github/scripts/catalyst-total-baseline.txt`）、UIKit-gated **111** 行（`.github/scripts/catalyst-uikit-baseline.txt`）。

> **治理说明**：本片遵循当前仓库最新治理（`README.md`、`~/.gemini/config/GEMINI.md`、`Workflow Routing V1.0.0`、`Review Routing V1.7.1`、`Superpowers`），`Workflow Routing` 分级为 **W3 — Full**。历史文档中的旧流程措辞（原 `AGENTS.md`/`CLAUDE.md`、三 Hat `SIGNOFF`、`codex-attest.sh`、强制中文非编码者验收清单等）已于 PR #213/#214 退役，仅继承其中的技术规格、测试要求与交接约束。

---

## 0. 本片是什么、方案比选与用户拍板决议

**一句话**：在 P1c-4/P1c-5 已经建好的多锚、节点渲染、节点拖动与样式泛化地基之上，交付 P1c 最后一个也是最复杂的工具片——**不定锚折线 `PolylineTool`（N ≥ 2 锚）**、**画制中临时 4 键底栏与独立锚点级撤销栈**、**节点选中态（Q20 禁复活 `selectionRGBA`）**与**折线删单节点三选一**，同时补齐 P1 类型行第 5 个图标。

### 0.1 已核实的代码现状事实（`origin/main` @ `4750fdca`）

| # | 事实 | 出处（`ios/Contracts/` 起） |
|---|---|---|
| F1 | 四集当前已扩展为 `[.horizontal, .trend, .channel, .rect]`；`.polyline` 已在 `DrawingToolType` 声明（`Models.swift:39`），尚未接入四处登记 | `Drawing/DrawingToolRegistry.swift:10-15`、`Models/Models.swift:46`、`Drawing/DrawingStyleAvailability.swift:28-49`、`Drawing/DrawingNodeGeometry.swift:33` |
| F2 | `DefaultDrawingInputController.shouldCommit` 直接判 `current.count >= impl.requiredAnchors.lowerBound`；对 `requiredAnchors = 2...Int.max` 的不定锚工具若不区分开区间，落第 2 锚就会自动提交 | `Drawing/DefaultDrawingInputController.swift:40-44` |
| F3 | `DrawingPendingGeometry.elements` 已经对任意 N 个 `pendingAnchors` 逐点投影并在相邻有效锚对间按 `.segment` 裁剪连线（1 锚→1 mark / 0 seg，2 锚→2 marks / 1 seg，3 锚→3 marks / 2 segs），天然满足 D106 | `Drawing/DrawingPendingGeometry.swift:32-90` |
| F4 | 主撤销栈 `TrainingEngine.drawingUndoEntry` 深度 1，`DrawingsDelta` 已有 `.replaced(before:after:at:)`；`DrawingUndoSourceGuardTests` 的 U-G4 钉死结构性写入共 `11` 处 | `Drawing/DrawingUndoEntry.swift:10-25`、`TrainingEngine/TrainingEngine.swift:40`、`Tests/.../Drawing/DrawingUndoSourceGuardTests.swift:288-317` |
| F5 | `DrawingSession` 持有全局画线状态与 `pendingAnchors` / `pendingAnchorPanel`；所有 mutator 均为 `internal`（`DrawingSessionSourceGuardTests` 钉死零 `public func`） | `Drawing/DrawingSession.swift:32-329`、`Tests/.../Drawing/DrawingSessionSourceGuardTests.swift:112-135` |
| F6 | `TrainingEngine.restoreDrawingSessionAfterPeriodChange()` 现用 `if !drawingSession.pendingAnchors.isEmpty { drawingSession.discardPendingAnchors() }`；若折线回退至 0 锚时仅看 `pendingAnchors.isEmpty`，切周期不会清 `pendingRedoAnchors` | `TrainingEngine/TrainingEngine.swift:447-472` |
| F7 | `DrawingBottomBar` 与 `TradeActionBar` / `ReviewControlBar` 均绑定 `BottomBarMetrics.height`，`DrawingBottomBarHeightTests` 在 390pt/430pt 验证等高（`≤0.5pt`）；`DrawingInteractionUISourceGuardTests` 锁定 `DrawingBottomBar` 恰 5 键且挂载在 `if isDrawingActive` 内 | `UI/DrawingModeBar.swift:8-66`、`Tests/.../Render/DrawingBottomBarHeightTests.swift:58-76`、`Tests/.../Render/DrawingInteractionUISourceGuardTests.swift:70-123` |
| F8 | `TrainingView.stylePanelWillBeVisible` 现定义为三元合取 `showsTradeButtons && isDrawingActive && typeRowExpanded`，并由 `DrawingInteractionUISourceGuardTests` G4b、 `DrawingTapHitShieldTests` 精确比对 | `UI/TrainingView.swift:153`、`Tests/.../Render/DrawingInteractionUISourceGuardTests.swift:325-331`、`Tests/.../Render/DrawingTapHitShieldTests.swift:139` |
| F9 | `DrawingNodeRenderer.draw` 只画日纯黑/夜纯白实心圆与代理三角（D107）；`DrawingColorResolver` 已无 `selectionRGBA`（Q20）；`DrawingLabelLayout.labelContent` 首行 `guard drawing.toolType == .horizontal` | `Drawing/DrawingNodeRenderer.swift:15-49`、`Drawing/DrawingColorResolver.swift:6-22`、`Drawing/DrawingLabelLayout.swift:66` |
| F10 | `DrawingTypeOverlay` 当前渲染 `[.horizontal, .trend, .channel, .rect]` 四个按钮，且守卫禁止内部出现 `activeDrawingTool` | `UI/DrawingTypeOverlay.swift:28-89`、`Tests/.../Render/DrawingInteractionUISourceGuardTests.swift:49-58` |
| F11 | 既有测试中多处以 `.polyline` 充当「未实现工具桩」（`DrawingUndoStackTests`、`DrawingObjectStyleEditTests`、`DrawingEditDurabilityGateTests`、`DrawingNodeGeometryTests` 等），本片接入 `.polyline` 后须统一迁移到 P2 未实现工具 `.golden` | `Tests/KlineTrainerContractsTests/`（`grep -rn '\.polyline'` 命中清单见 §3） |

### 0.2 核心方案比选（Approaches）与用户拍板决议（2026-12-02，全部采纳方案 A）

1. **Q4：折线 `[回退]` 连点退到 0 锚时的行为**
   - **方案 A（采纳）**：**停留在 0 锚的临时 4 键态**。`[回退]` 置灰、`[完成划线]` 置灰、`[前进]` 保持亮起（可立即恢复刚退掉的第 1 锚）、`[取消划线]` 可用；保留 `pendingAnchorPanel` 以保证 `[前进]` 恢复后仍归属原面板。在 0 锚态再落新锚即成为新第 1 锚并清空 `[前进]` 栈；点 `[取消划线]` / 切工具 / 切周期 / 退出画线时换回常规 5 键。
   - **方案 B（未采）**：退到 0 锚等价「取消划线」自动切回 5 键。缺点：误多点一次 `[回退]` 即不可逆丢失整条 `[前进]` 栈，无法通过 `[前进]` 救回第 1 锚。

2. **Q5：折线仅落 1 锚（或 0 锚）时点击「完成划线」的行为**
   - **方案 A（采纳）**：**UI 置灰禁用 + 路由层 fail-closed 拒绝（保留第 1 锚）**。`pendingAnchors.count < 2` 时 `[完成划线]` 置灰不可点；路由层 `finishPolylineDraft` 对 `< 2` 锚直接返回 `false`，既不落库也不丢弃第 1 锚，维持 4 键态等待继续落第 2 锚或主动取消。（若落了 ≥2 锚但全部点在屏幕坐标系下完全重合导致 `isDrawingVisible == false`，则走 `commitPendingAndSelect` 既有的不可见拒交并清 pending 收尾，绝不产不可渲染线。）
   - **方案 B（未采）**：按钮保持可点，点击即丢弃单锚退回 5 键。缺点：不符合本仓「不可执行动作真置灰」原则，且误触易丢第 1 锚。

3. **P1c-6-N9：仅剩 2 个节点的折线选中某节点后删单点的行为**
   - **方案 A（采纳）**：**拒绝单节点删除；UI 退化为普通二选一「确定删除划线？」**。当折线 `anchors.count <= 2` 时，即使选中了某节点，点 🗑 也只弹普通二选一 `[删除] [取消]`（不出现「删除选中节点」选项）；同时引擎 `removeDrawingAnchor` 与路由 `canDeleteSelectedNode` 双道 fail-closed 拒绝 `anchors.count <= 2`，绝不留下单锚折线。
   - **方案 B（未采）**：仍弹三选一，选「删除选中节点」时自动转为删整条。缺点：文案与实际动作不一致，容易引发误删。

4. **节点选中态视觉与交互（Q20 / D107 / D108）**
   - **方案 A（采纳）**：**同色系（日纯黑 / 夜纯白）外环靶标**。普通节点保持既有实心圆（直径 `d`）；被选中的单个真节点在实心圆核外留 `2pt` 间隙绘制 `1.5pt` 宽同色系 ink 细环（`DrawingNodeRenderer.inkRGBA(scheme:)`），裁剪在 `mainChartFrame` 内。严禁复活 `selectionRGBA` 或修改线色。
   - **方案 B / C（未采）**：空心同心环（在蜡烛实体上对比度下降）或仅放大实心圆（粗线档辨识度弱）。

5. **临时 4 键触发时机与画制中浮层样式面板处理**
   - **方案 A（采纳）**：**选「折线」图标时维持常规 5 键（允许收展类型行/调默认样式/主撤销），落第 1 锚后进入 4 键态并临时隐藏浮层样式面板**（同时清盾避免遮挡落点）；退出 4 键态后自动恢复原 `typeRowExpanded` 展示的样式面板并重收敛盾。
   - **方案 B（未采）**：4 键态下保留浮层样式面板。缺点：4 键态底栏无「类型」收展键，大面积浮层与 shield 会挡住用户连续落多段折线的点击区。

---

## 1. 决策（D157–D166）

### D157　`PolylineTool`（N ≥ 2 锚）：分段裁剪、渲染、命中与可见性同源（D131 / D108 / G5b）

新增跨平台文件 `ios/Contracts/Sources/KlineTrainerContracts/Drawing/PolylineTool.swift`（仅 `import CoreGraphics`，`@MainActor public struct PolylineTool: DrawingTool`）：

1. **协议契约**：
   - `public static var type: DrawingToolType { .polyline }`
   - `public var requiredAnchors: ClosedRange<Int> { 2...Int.max }`（开区间语义：至少 2 锚成线，上限不封顶；`DrawingNodeGeometry.marks` 的 `prefix(max(0, maxAnchors))` 在 `Int.max` 下投影全部锚点）。
   - `private static let hitTolerance: CGFloat = 8`（与水平线、趋势线、通道线、箱体一致）。
2. **统一可见线段纯函数（render / hitTest / isVisible 唯一共用，D131）**：
   - `nonisolated static func visibleSegments(for drawing: DrawingObject, mapper: CoordinateMapper) -> [(start: CGPoint, end: CGPoint)]?`
   - **前置校验（fail-closed）**：
     - `guard drawing.anchors.count >= 2 else { return nil }`；
     - `let frame = mapper.viewport.mainChartFrame; guard frame.width > 0, frame.height > 0 else { return nil }`；
     - 遍历 `drawing.anchors` 计算屏幕点列表 `points: [CGPoint?]`：对每个锚点先用 `anchor.candleIndex.subtractingReportingOverflow(mapper.viewport.startIndex)` 检查溢出，再算 `x = mapper.indexToX(anchor.candleIndex)`、`y = mapper.priceToY(anchor.price)`；若溢出或 `!x.isFinite || !y.isFinite`，该锚位置记 `nil`（使与该无效锚相邻的两段各自独立 fail-closed，不牵连其余有效段，同时与 `DrawingPendingGeometry` 行为对齐）。
     - 遍历 `0..<(points.count - 1)`：对每一对相邻有效端点 `(p1, p2)` 调用 `TrendLineTool.clipSegmentPoints(p1: p1, p2: p2, subType: .segment, frame: frame)`；非 `nil` 则收入 `segments`（**注意：折线无视 `drawing.lineSubType`**，每段恒按 `.segment` 连接相邻锚点，不向两端延伸）。
     - 若 `segments.isEmpty`（如所有点重合、全部点超框、或全部相邻对均不可见）→ fail-closed 返回 `nil`；否则返回非空的 `segments`。
3. **渲染与命中（D108 / G5b）**：
   - `render(ctx:mapper:drawing:scheme:isSelected:)`：`_ = isSelected`（绝不变蓝），调用 `Self.visibleSegments(for: drawing, mapper: mapper)`，使用 `DrawingColorResolver.resolve(drawing.colorToken, scheme: scheme)`、`HorizontalLineTool.lineWidth(forThickness: drawing.thickness)` 与 `HorizontalLineTool.dashPattern(for: drawing.lineStyle)` 依次描边每条可见段。
   - `hitTest(point:mapper:drawing:)`：调用 `Self.visibleSegments(for: drawing, mapper: mapper)`，若存在任一段满足 `TrendLineTool.distanceFromPoint(point, toSegmentStart: seg.start, end: seg.end) <= Self.hitTolerance` 返回 `true`，否则 `false`。
   - `isVisible(drawing:mapper:)`：返回 `Self.visibleSegments(for: drawing, mapper: mapper) != nil`。

---

### D158　四处登记、Q14 样式规则与类型行第 5 个图标

1. **四集等价扩展为 5 工具全集**：
   - `DrawingToolRegistry.tools`（`Drawing/DrawingToolRegistry.swift`）：加入 `.polyline: PolylineTool()`；
   - `DrawingToolType.implemented`（`Models/Models.swift`）：`[.horizontal, .trend, .channel, .rect, .polyline]`；
   - `DrawingStyleAvailability.styleRules`（`Drawing/DrawingStyleAvailability.swift`）：加入 `.polyline` 行（严格遵守 Q14 交接与 D120）：
     ```swift
     .polyline: ToolStyleRules(
         renderableLineSubType: { _ in true },
         uiLineSubTypeEnabled: { _ in false },
         labelModeEnabled: { _, _ in false }
     )
     ```
     效果：无论 `defaultStyle.lineSubType` 当前是 `.straight` / `.ray` / `.segment`，折线均可正常落线、选中、改色/粗细/线样式、加解锁与删除；同时样式面板上「线型子类」整行灰、「标注」整块灰，`hasAnyEnabledLabelMode(.polyline) == false`（不篡改 `defaultStyle.labelMode`）。
   - `DrawingNodeGeometry.toolsWithNodes`（`Drawing/DrawingNodeGeometry.swift`）：`[.horizontal, .trend, .channel, .rect, .polyline]`。
   - `DrawingLabelLayout.labelContent` 保持 `guard drawing.toolType == .horizontal else { return nil }` 不变（折线无标注）。
2. **类型行第 5 个图标（填满 P1 5 工具骨架，D22）**：
   - `DrawingTypeOverlay.swift` 将工具数组扩为 `[DrawingToolType.horizontal, .trend, .channel, .rect, .polyline]`；
   - `.polyline` 使用轻量 `Canvas`（`16x16`，与 `.channel` 同族）绘制三段折线与拐点轮廓，`.accessibilityLabel("折线")`；
   - 严守 `DrawingInteractionUISourceGuardTests`：视图内零 `activeDrawingTool` 标识符，保持 `let isLit = isDrawMode && activeTool == t`、`.stroke(isLit ? Color.accentColor : Color.secondary.opacity(0.35), lineWidth: 1.5)`、`.foregroundStyle(isLit ? Color.accentColor : Color.secondary)` 与三态 `.accessibilityValue` 不变。

---

### D159　不定锚输入提交判据（区分固定锚工具与开区间工具）

在 `Drawing/DefaultDrawingInputController.swift` 中修正 `shouldCommit(current:tool:)`：

```swift
public func shouldCommit(current: [DrawingAnchor], tool: DrawingToolType) -> Bool {
    guard DrawingToolType.implemented.contains(tool),
          let impl = DrawingToolRegistry.tools[tool] else { return false }
    let range = impl.requiredAnchors
    // 固定锚数工具（horizontal=1...1, trend=2...2, rect=2...2, channel=3...3）达标即自动提交；
    // 不定锚工具（polyline=2...Int.max）单击永远只追加锚点，靠底栏「完成划线」显式提交。
    guard range.lowerBound == range.upperBound else { return false }
    return current.count >= range.lowerBound
}
```

> **依据**：`DrawingTool.requiredAnchors` 保持单一真相（Q12 / G1 不破坏），仅通过 `lowerBound == upperBound` 判断是否支持单击自动提交，无需向 `DrawingTool` 协议或 `styleRules` 增加冗余字段。

---

### D160　锚点级独立撤销栈与折线画制态生命周期（`DrawingSession` + `TrainingEngine`，第二套栈严格隔离）

1. **第二套栈归属与存储属性（全部落在 `DrawingSession.swift`，与 `TrainingEngine.drawingUndoEntry` 及 `drawingsRevision` 零共享、零持久化）**：
   - `public private(set) var isPolylineDraftActive: Bool = false`
     仅当在 `.draw` 模式、当前工具为 `.polyline` 且落过第 1 锚后置 `true`；一直持续到完成划线、取消划线、切工具、切周期、切模式或退出画线会话为止。
   - `public private(set) var pendingRedoAnchors: [DrawingAnchor] = []`
     存储当前折线画制会话被 `[回退]` 弹出的锚点（栈顶 = 数组末尾，LIFO）。
   - > **实施警告（`@Observable` 内存布局）**：`DrawingSession` 标注 `@Observable`，新增存储属性后跑 host `swift test` 前必须执行 `rm -rf ios/Contracts/.build` 全量重编，防止增量布局错位触发随机 SIGSEGV。
2. **状态转移规则（全部 mutator 保持 `internal`，严守 `DrawingSessionSourceGuardTests`）**：
   - `addAnchor(_ anchor: DrawingAnchor, panel: PanelId)`：
     - `guard drawingModeActive, let tool = activeDrawingTool, mode == .draw else { return }`；
     - 若 `pendingAnchorPanel` 非空且 `!= panel`，先调 `discardPendingAnchors()`（跨面板丢旧 draft 并退出旧 4 键态，然后重新在新面板起第 1 锚）；
     - `pendingAnchors.append(anchor)`；
     - `pendingAnchorPanel = panel`；
     - `pendingRedoAnchors = []`（**P1c-6-N4**：回退后再落新锚，前进栈立即清空置灰）；
     - `if tool == .polyline { isPolylineDraftActive = true }`。
   - `@discardableResult func undoPendingAnchor() -> Bool`：
     - `guard drawingModeActive, mode == .draw, activeDrawingTool == .polyline, isPolylineDraftActive, let last = pendingAnchors.popLast() else { return false }`；
     - `pendingRedoAnchors.append(last)`；
     - 注意：**不置 `isPolylineDraftActive = false`、不清 `pendingAnchorPanel`**（落地 **Q4 = 1A**：退到 0 锚时仍停在 4 键态，保留 `[前进]` 与原面板归属以便恢复第 1 锚）；
     - 返回 `true`；全程不触碰 `TrainingEngine.drawingUndoEntry` 与 `drawingsRevision`（**P1c-6-N2**）。
   - `@discardableResult func redoPendingAnchor() -> Bool`：
     - `guard drawingModeActive, mode == .draw, activeDrawingTool == .polyline, isPolylineDraftActive, let restored = pendingRedoAnchors.popLast() else { return false }`；
     - `pendingAnchors.append(restored)`；
     - 返回 `true`；全程不触碰 `TrainingEngine.drawingUndoEntry` 与 `drawingsRevision`（**P1c-6-N2**）。
   - `discardPendingAnchors()`：
     - `pendingAnchors = []`；
     - `pendingRedoAnchors = []`；
     - `pendingAnchorPanel = nil`；
     - `isPolylineDraftActive = false`。
   - `commitPending(panelPosition: Int) -> DrawingObject?`：
     - 保持原有同周期校验 + `defaultStyle.projected(for: tool)` + `base.withStyle(s)`；其内部的 `discardPendingAnchors()` 会顺带清掉 `pendingRedoAnchors` 与 `isPolylineDraftActive`。
3. **关键生命周期堵漏（防 0 锚残留与混周期复活）**：
   - `TrainingEngine.restoreDrawingSessionAfterPeriodChange()`（`TrainingEngine.swift:449`）：
     原代码 `if !drawingSession.pendingAnchors.isEmpty { drawingSession.discardPendingAnchors() }` **不足以**防住「落第 1 锚 → 点 `[回退]` 退到 0 锚 → 竖滑切周期 → 点 `[前进]` 复活旧周期锚点」的漏洞。必须改为：
     ```swift
     if !drawingSession.pendingAnchors.isEmpty || drawingSession.isPolylineDraftActive {
         drawingSession.discardPendingAnchors()
     }
     ```
   - `activate(tool:)`（同工具幂等不丢草稿；换工具清草稿与 `isPolylineDraftActive`）、`setMode(.select)`、`deactivate()`、`endDrawingSessionIfActive()`（含交易切换路径）均经 `discardPendingAnchors()` 自动归零 `isPolylineDraftActive` 与 `pendingRedoAnchors`，保证 **P1c-6-N11** 绝不卡死在 4 键态。
   - **ChartContainerView 立即重绘**：`handleDrawingTap` `.draw` 分支落锚后，因为 `shouldCommit` 对 `.polyline` 返回 `false`，现有的 `rebuildRenderState(bounds: view.bounds)` 路径会把第 1、2、3… 锚与线段即时刷上画布（满足 **P1c-6-N1** D106 逐点实时呈现）。

---

### D161　画制中临时 4 键底栏与画制中浮层样式面板隐藏（`DrawingModeBar` + `DrawingEditRouter` + `TrainingView`）

1. **路由层谓词与动作（`Drawing/DrawingEditRouter.swift`，host 全覆盖）**：
   - `static func isPolylineDraftActive(engine: TrainingEngine) -> Bool`：
     `let s = engine.drawingSession; return engine.flow.mode != .review && s.drawingModeActive && s.mode == .draw && s.activeDrawingTool == .polyline && s.isPolylineDraftActive`
     （复盘态无底栏 swap，`flow.mode != .review` 为纵深防护。）
   - `static func canFinishPolyline(engine: TrainingEngine) -> Bool`：
     `isPolylineDraftActive(engine: engine) && engine.drawingSession.pendingAnchors.count >= 2`（落地 **Q5 = 2A**：`< 2` 锚为 `false`）。
   - `static func canUndoPolylineAnchor(engine: TrainingEngine) -> Bool`：
     `isPolylineDraftActive(engine: engine) && !engine.drawingSession.pendingAnchors.isEmpty`（落地 **Q4 = 1A**：0 锚为 `false`）。
   - `static func canRedoPolylineAnchor(engine: TrainingEngine) -> Bool`：
     `isPolylineDraftActive(engine: engine) && !engine.drawingSession.pendingRedoAnchors.isEmpty`（落地 **P1c-6-N4**）。
   - `@discardableResult static func undoPolylineAnchor(engine: TrainingEngine) -> Bool`：
     `guard isPolylineDraftActive(engine: engine) else { return false }; return engine.drawingSession.undoPendingAnchor()`
   - `@discardableResult static func redoPolylineAnchor(engine: TrainingEngine) -> Bool`：
     `guard isPolylineDraftActive(engine: engine) else { return false }; return engine.drawingSession.redoPendingAnchor()`
   - `static func cancelPolylineDraft(engine: TrainingEngine)`：
     `engine.drawingSession.discardPendingAnchors()`（丢弃全部草稿与 `pendingRedoAnchors`，退出 `isPolylineDraftActive`，保持画线模式与 `.polyline` 工具以便连续画下一条，满足 **P1c-6-N5**）。
   - `@discardableResult static func finishPolylineDraft(engine: TrainingEngine) -> Bool`：
     - `guard canFinishPolyline(engine: engine) else { return false }`（**< 2 锚 fail-closed：返回 `false`、保留第 1 锚、维持 4 键态，Q5 = 2A / P1c-6-N6**）；
     - 读取 `let session = engine.drawingSession`、`guard let panel = session.pendingAnchorPanel, let mapper = session.viewportMapper(for: panel) else { return false }`；
     - **关于 mapper 来源的显式说明（相对 `commitPendingAndSelect` §5.1 约束 2 的合理偏离）**：`commitPendingAndSelect` 头注钉死点击路径应传「本次 tap 现算的 mapper」，不得在点击路径改用 `session.viewportMapper(for:)`；但「完成划线」是由底栏按钮触发而非图表 tap，没有 tap-time `mapper` 可传，因此此处必须读取 `session.viewportMapper(for: panel)`（该面板最近一次真实渲染所用视口；空蜡烛/零尺寸时已被 R2-M2 清为 `nil` → 此处直接 fail-closed 返 `false` 并保留草稿，绝不误提交或误清草稿）。
     - 调用 `commitPendingAndSelect(panel: panel, mapper: mapper, engine: engine)`：
       - 若多锚有效可见 → 经 `routeAndSelect` 入 `engine.drawings`（写主撤销栈 `.inserted` 一条）、清空草稿退出 4 键态、自动选中新折线（`selectedDrawingID = new.id`, `selectedNodeIndex = nil`，⚠️ 若要保持连续画线模式且自动选中新线，注意 `setCommittedSelection` 在 `mode == .draw` 下授予选中，与 `TrendLineTool`/`ChannelTool`/`RectTool` 完全一致！）；
       - 若多锚在当前视口全重合或全不可见（`isDrawingVisible == false`）→ `commitPendingAndSelect` 内部已丢弃 pending（退出 4 键态）并 `clearSelection()`，绝不产不可渲染线；
     - 返回 `engine.drawingSession.selectedDrawingID != nil`（或若因 `isDrawingVisible == false` 被丢弃返回 `false`）。
     - **说明（与现有单/多锚工具一致性）**：`commitPendingAndSelect` 的既有注释钉死它是 `commitPending` 与 `routeDrawingCommit` 在 `Sources/` 里的唯一调用点（`DrawingAutoSelectSourceGuardTests` G1 / G1b），因此 `finishPolylineDraft` **必须复用** `commitPendingAndSelect` 而非另开 `routeDrawingCommit` 调用点！
2. **UI 视图 `PolylineDraftBottomBar`（`UI/DrawingModeBar.swift`）**：
   - 保持 `DrawingBottomBar`（5 键常规底栏）原样不动，在同一文件新增 `struct PolylineDraftBottomBar: View`：
     - 接收 `finishEnabled: Bool`、`undoEnabled: Bool`、`redoEnabled: Bool`、`onCancel: () -> Void`、`onFinish: () -> Void`、`onUndo: () -> Void`、`onRedo: () -> Void`；
     - 内含等宽 4 键（`HStack(spacing: 8)` + 每个按钮 `.frame(maxWidth: .infinity)`）：
       1. `Button("取消划线", action: onCancel)`（`.accessibilityLabel("取消划线")`）
       2. `Button("完成划线", action: onFinish).disabled(!finishEnabled)`（`.accessibilityLabel("完成划线")`）
       3. `Button("回退", action: onUndo).disabled(!undoEnabled)`（`.accessibilityLabel("回退")`）
       4. `Button("前进", action: onRedo).disabled(!redoEnabled)`（`.accessibilityLabel("前进")`）
     - 显式绑定 `.frame(height: BottomBarMetrics.height)` 与 `.background(.bar, ignoresSafeAreaEdges: .bottom)`，与其余三个底栏完全等高（`DrawingBottomBarHeightTests` 扩展覆盖 4 个底栏）。
     - 视图内部零业务逻辑、零 `engine`/`session` 引用。
3. **`TrainingView` 接线与画制中样式面板隐藏（5A）**：
   - 在 `if showsTradeButtons { if isDrawingActive { ... } }` 内分流：
     ```swift
     if DrawingEditRouter.isPolylineDraftActive(engine: engine) {
         PolylineDraftBottomBar(
             finishEnabled: DrawingEditRouter.canFinishPolyline(engine: engine),
             undoEnabled: DrawingEditRouter.canUndoPolylineAnchor(engine: engine),
             redoEnabled: DrawingEditRouter.canRedoPolylineAnchor(engine: engine),
             onCancel: { DrawingEditRouter.cancelPolylineDraft(engine: engine) },
             onFinish: { _ = DrawingEditRouter.finishPolylineDraft(engine: engine) },
             onUndo: { _ = DrawingEditRouter.undoPolylineAnchor(engine: engine) },
             onRedo: { _ = DrawingEditRouter.redoPolylineAnchor(engine: engine) }
         )
     } else {
         DrawingBottomBar(...)
     }
     ```
   - `stylePanelWillBeVisible` 更新为四元合取：
     `private var stylePanelWillBeVisible: Bool { showsTradeButtons && isDrawingActive && typeRowExpanded && !DrawingEditRouter.isPolylineDraftActive(engine: engine) }`
   - 在 `trainingContent` 上追加 `.onChange(of: engine.drawingSession.isPolylineDraftActive) { _, _ in syncPanelShields() }`，**插入位置固定在 `.onChange(of: stylePanelPosition)` 之后、`.onChange(of: engine.tick.globalTickIndex)` 之前**（避免落入既有的 `drawingModeActive` / `typeRowExpanded` / `stylePanelPosition` 切片窗口而稀释 `DrawingStylePanelSourceGuardTests` 的切片边界），确保进入 4 键态瞬间即清掉浮层 shield、退出 4 键态瞬间按 `typeRowExpanded` 重新置 `.pending` 并经 `ChartPanelsContainer` 收敛盾！
   - > **G14 / `DrawingAutosaveTriggersModifier` 检查**：上述 4 键底栏与 `DrawingSession` 草稿操作不改 `engine.drawings`、不改 `drawingsRevision`、不改 `defaultStyle`，仅在真正点「完成划线」成功调用 `routeDrawingCommit` → `appendDrawing` 时才触发 `drawingsRevision += 1` 落盘，完全符合隔离要求。

---

### D162　节点选中态：单节点状态、点击分流与同色系靶标渲染（Q20 / D107 / D108）

1. **`DrawingSession` 节点选中态字段与 mutator**：
   - 新增存储属性：`public private(set) var selectedNodeIndex: Int? = nil`（瞬时 UI 状态，绝不落盘）。
   - 新增 `internal` mutator：
     - `func setSelectedNodeIndex(_ index: Int?)`：仅当 `drawingModeActive && mode == .select && selectedDrawingID != nil && tapSelectionAllowed()` 时允许写入非 `nil` 值；否则清为 `nil`（fail-closed）。
     - `func clearSelectedNode()`：`selectedNodeIndex = nil`。
   - **自动清空不变量**（构造保证，防止节点选中态跨线/跨态/跨拖动残留）：
     - `assignSelection(id:panel:)` 内部第一行增加 `selectedNodeIndex = nil`（选中新线或提交自动选中时，默认不选中任何节点）；
     - `clearSelection()` 内部增加 `selectedNodeIndex = nil`；
     - `beginNodeDrag(_:anchor:)` 内部增加 `selectedNodeIndex = nil`（开始拖动节点时清掉节点选中态；避免拖动中途/结束后留下陈旧节点高亮）。
2. **点击选中路由（`DrawingEditRouter.handleSelectTap`，host 可测）**：
   将原先散在 `ChartContainerView.Coordinator.handleDrawingTap` `.select` 分支内的 `DrawingHitTester.firstHit` 逻辑收口到 `DrawingEditRouter.handleSelectTap(at point: CGPoint, panel: PanelId, mapper: CoordinateMapper, engine: TrainingEngine)`（`ChartContainerView.handleDrawingTap` 仍保留前置的 `settleDeceleration` / `rebuildRenderState` / `candleStep > 0` / **三态 `session.shield` switch（在 `switch session.mode` 之前，对 `.draw` 与 `.select` 均生效，路由内不重复判盾）** / `flow.mode != .review` / `nodeDragInFlight` 门与尾部的 `rebuildRenderState`，并同步将 `DrawingAutoSelectSourceGuardTests` G5 的 `setSelection(id:` 唯一调用点断言更新为 `Drawing/DrawingEditRouter.swift`，见 §3）：
   ```swift
   static func handleSelectTap(at point: CGPoint, panel: PanelId,
                               mapper: CoordinateMapper, engine: TrainingEngine) {
       let session = engine.drawingSession
       guard engine.flow.mode != .review,
             session.drawingModeActive,
             session.mode == .select,
             !nodeDragInFlight(engine: engine) else { return }

       let ordered = RenderStateBuilder.visibleDrawings(
           engine: engine, panel: panel, tick: engine.tick.globalTickIndex)

       // ① 若本面板已选中一条折线：优先判定是否点中该折线某个可见真节点（节点选中态）
       if session.selectedPanel == panel,
          let selID = session.selectedDrawingID,
          let currentSelected = ordered.last(where: { $0.id == selID }),
          currentSelected.toolType == .polyline,
          let tool = DrawingToolRegistry.tools[.polyline],
          let nodeIdx = DrawingNodeGeometry.hitTestNode(
              point: point, drawing: currentSelected, mapper: mapper,
              isVisible: tool.isVisible(drawing: currentSelected, mapper: mapper),
              maxAnchors: tool.requiredAnchors.upperBound) {
           session.setSelectedNodeIndex(nodeIdx)
           return
       }

       // ② 否则按常规最上层优先命中线
       if let hit = DrawingHitTester.firstHit(in: ordered, point: point, mapper: mapper,
                                              tools: DrawingToolRegistry.tools) {
           if session.selectedPanel == panel, session.selectedDrawingID == hit.id {
               // 再点同一条线的非节点区域：保留线选中、清除节点选中态
               session.clearSelectedNode()
           } else {
               session.setSelection(id: hit.id, panel: panel)
           }
       } else {
           session.clearSelection()
       }
   }
   ```
   - **行为校验**：
     - 点中未选中的折线 → 先选中整条折线（`selectedNodeIndex == nil`）；再点它的第 `k` 个节点 → `selectedNodeIndex = k`；再点另一个节点 `m` → `selectedNodeIndex = m`；再点同一条折线线段非节点处 → `selectedNodeIndex = nil`（线仍选中）；点空白处 → 线与节点都取消选中。
     - 对非折线工具（`.horizontal` / `.trend` / `.channel` / `.rect`）→ 不进入①支，`selectedNodeIndex` 恒 `nil`。
3. **渲染端（`KLineRenderState` + `RenderStateBuilder` + `DrawingNodeRenderer` + `KLineView` + `ChartContainerView`）**：
   - `KLineRenderState` 新增 `public let selectedNodeIndex: Int?`（`init` 默认 `= nil`，`.empty` 为 `nil`，向后源码兼容）；
   - `RenderStateBuilder.make` 在 `selectedDrawingID` 同处按 `(selectedPanel == panel)` 填入 `selectedNodeIndex: engine.drawingSession.selectedPanel == panel ? engine.drawingSession.selectedNodeIndex : nil`；
   - `ChartContainerView.Coordinator.rebuildRenderState` 在 `guard bounds.width > 0` **之前**追加订阅读取：
     `_ = engine.drawingSession.selectedNodeIndex`
     `_ = engine.drawingSession.isPolylineDraftActive`
     （遵守 `DrawingSessionSourceGuardTests` G5 位置纪律）；
   - `KLineView.drawSelectionNodes` 透传 `selectedNodeIndex: renderState.selectedNodeIndex` 给 `DrawingNodeRenderer.draw`；
   - `DrawingNodeRenderer.draw(..., selectedNodeIndex: Int? = nil)`（保持尾参默认 `nil` 兼容所有既有调用点）：
     - 先按既有逻辑画所有 `.real` 实心圆与 `.proxy` 三角；
     - 若 `selectedNodeIndex` 命中某个 `.real(let idx, let p)` 且 `idx == selectedNodeIndex`：
       在以 `p` 为圆心、半径 `(d / 2) + 2 + 0.75`（即在实心圆外留 `2pt` 间隙）处用同一 `inkRGBA(scheme: scheme)` 描边 `1.5pt` 宽同心圆环（`ctx.setLineWidth(1.5)` + `ctx.strokeEllipse(in: ...)`），同样受 `ctx.clip(to: frame)` 约束，**绝不使用 `selectionRGBA` 或蓝色（Q20）**。

---

### D163　折线删单节点、主撤销栈按原下标恢复与三选一确认框

1. **引擎第 6 个 `drawings` 写入 API：`TrainingEngine.removeDrawingAnchor(id:anchorIndex:)`**（`TrainingEngine.swift`，`internal` 级别，遵守 D79 / U-G4）：
   - 严格对齐 `updateDrawingAnchor`（`TrainingEngine.swift:1280-1315`）的门控结构：
     - ⓪ `guard flow.mode != .review else { return false }`
     - ① `guard !id.isEmpty else { return false }` + `let matches = drawings.indices.filter { drawings[$0].id == id }; guard matches.count == 1, let i = matches.first else { return false }`
     - ② `let old = drawings[i]; guard !old.locked else { return false }`
     - ②b `guard old.toolType == .polyline, DrawingStyleAvailability.isEditableToolType(old.toolType) else { return false }`（仅折线支持删单节点，母 spec §6/§7）
     - ③ `guard !loadedDrawingsLossy.hasKnownFutureEnumValues(liveIds: [id]), !loadedDrawingsLossy.hasKnownFutureFields(liveIds: [id]) else { return false }`
     - ④ **最小节点硬门（3A / P1c-6-N9）**：`guard old.anchors.count >= 3, old.anchors.indices.contains(anchorIndex) else { return false }`
   - 执行移除与替换：
     - `var anchors = old.anchors; anchors.remove(at: anchorIndex)`
     - 显式逐字段构造 `updated = DrawingObject(..., anchors: anchors, ..., period: old.period, ...)`（`period` 显式传 `old.period`，即使删的是下标 0 也不重新推导 `period`）；
     - `drawings[i] = updated`；
     - `recordDrawingUndoDelta(.replaced(before: old, after: updated, at: i))`（主撤销栈记为单条 `.replaced`——点 ↩ 时 `applyUndoEntry` 直接 `drawings[i] = old`，被删节点精确回到原下标 `anchorIndex`，而非追加到末尾，满足 **P1c-6-N8**！）；
     - `drawingsRevision += 1`；
     - 返回 `true`。
2. **路由层判据与删单节点路由（`DrawingEditRouter.swift`）**：
   - `static func shouldOfferSingleNodeDelete(engine: TrainingEngine) -> Bool`（UI 弹框分流用；与 `deleteButtonEnabled` 同源读 `selectionGeometryVisible` 提示）：
     ```swift
     guard !nodeDragInFlight(engine: engine),
           editableIgnoringGeometry(engine: engine),
           engine.drawingSession.selectionGeometryVisible,
           let d = uniqueSelected(engine: engine),
           d.toolType == .polyline,
           d.anchors.count >= 3,
           let idx = engine.drawingSession.selectedNodeIndex,
           d.anchors.indices.contains(idx) else { return false }
     return true
     ```
     - 若选中折线但 `selectedNodeIndex == nil`（**P1c-6-N10**）、或 `d.anchors.count <= 2`（**P1c-6-N9 / 3A**）、或选中非折线工具 → 均返回 `false`，🗑 弹普通二选一「确定删除划线？」。
   - `static func canDeleteSelectedNode(engine: TrainingEngine) -> Bool`（路由写入门，**现算**几何可见）：
     `editableIgnoringGeometry(engine: engine) && selectionGeometryVisible(engine: engine) && selectedPolylineDeletableNodeIndex(engine: engine) != nil`
     （其中 `selectedPolylineDeletableNodeIndex` 校验 `d.toolType == .polyline && d.anchors.count >= 3` 且 `selectedNodeIndex` 在 `d.anchors.indices` 内）。
   - `@discardableResult static func deleteSelectedNode(engine: TrainingEngine) -> Bool`（确认框「删除选中节点」按钮的唯一调用点）：
     - `guard !nodeDragInFlight(engine: engine) else { return false }`
     - `defer { syncSelectionByState(engine: engine) }`
     - `guard canDeleteSelectedNode(engine: engine), let d = uniqueSelected(engine: engine), let panel = engine.drawingSession.selectedPanel, let mapper = engine.drawingSession.viewportMapper(for: panel), let idx = engine.drawingSession.selectedNodeIndex else { return false }`
     - **防删点退化幽灵线守卫**：构造移除 `idx` 后的临时候选 `DrawingObject`（`anchors` 去掉 `idx`，显式传 `period: d.period`），校验 `isDrawingVisible(candidate, mapper: mapper)` 为 `true`（例如用户画 `[A, B, A]` 三点折线，若删掉 `B` 会变成 `[A, A]` 零长度不可渲染线，此时 fail-closed 拒删并保持原状；正常 3+ 节点折线删点后必然重连可见）。
     - 调用 `let ok = engine.removeDrawingAnchor(id: d.id, anchorIndex: idx)`；
     - 若 `ok`，调用 `engine.drawingSession.clearSelectedNode()`（清除已删节点的选中下标，保留整条折线选中态以便用户直观看到重连后的线段与剩余节点）。
     - 返回 `ok`。
   - **选中态与撤销同步强化**：
     - `syncSelectionByState` 除既有「`!visible.contains` 则 `clearSelection()`」外，再补一条校验：若当前 `visible.last(where: { $0.id == id })` 的 `toolType != .polyline` 或 `selectedNodeIndex` 越界，则调 `clearSelectedNode()`；
     - `DrawingEditRouter.undo(engine:)` 与 `redo(engine:)` 在调用 `engine.undoDrawing()` / `redoDrawing()` 之后显式调 `engine.drawingSession.clearSelectedNode()`（避免撤销删节点或重做删节点后保留旧下标导致高亮错位或越界）。
3. **`TrainingView` 删除三选一弹窗接线**：
   - 新增 `@State private var confirmingDeletePolylineNode = false`；
   - `DrawingBottomBar` 的 `onDelete` 闭包在 `TrainingView` 分流：
     - 若 `DrawingEditRouter.shouldOfferSingleNodeDelete(engine: engine)` 为 `true` → `confirmingDeletePolylineNode = true`；
     - 否则 → `confirmingDeleteDrawing = true`；
   - 保持既有 `.confirmationDialog("确定删除划线？", isPresented: $confirmingDeleteDrawing, ...)` 原样存在，新增并行确认框：
     ```swift
     .confirmationDialog("删除折线", isPresented: $confirmingDeletePolylineNode,
                         titleVisibility: .visible) {
         Button("删除选中节点", role: .destructive) {
             DrawingEditRouter.deleteSelectedNode(engine: engine)
         }
         Button("删除整条划线", role: .destructive) {
             DrawingEditRouter.deleteSelected(engine: engine)
         }
         Button("取消", role: .cancel) {}
     } message: {
         Text("已选中折线上的一个节点，要删除哪一部分？")
     }
     ```
   - ⚠️ **源码守卫检查**：注意 `DrawingInteractionUISourceGuardTests.deleteGoesThroughConfirmation`（`:181`, `:184`）原断言 `onDelete: { confirmingDeleteDrawing = true }` 与 `deleteSelected` 恰出现 1 次。本片需同步更新该守卫：允许 `onDelete` 按 `shouldOfferSingleNodeDelete` 在 `confirmingDeletePolylineNode` 与 `confirmingDeleteDrawing` 间二选一，且 `deleteSelected` 在 `TrainingView` 可合法出现 2 次（普通确认框 1 次 + 折线三选一「删除整条划线」1 次）与 `deleteSelectedNode` 恰好 1 次（见 §5）。

---

### D164　节点拖动与折线多锚兼容（复用 P1c-3 通用机制 + 节点高亮清理）

- `DrawingNodeDrag`、`ChartContainerView.captureNodeDragCandidate` / `handleNodeDrag` 已经从 `tool.requiredAnchors.upperBound` 读取最大锚数，对折线（`upperBound == Int.max`）自动覆盖所有 N 个锚点，无需修改拖动算法本身；
- 开始拖节点（`DrawingSession.beginNodeDrag`）自动清空 `selectedNodeIndex`，防止拖完一个节点后旧节点选中环残留；
- 拖动中间任一节点到与其相邻两锚重合时，若整条折线其余线段仍可见，折线仍保持可见（`.isVisible == true`）且 `producesRealNode == true`；若仅 2 锚折线将节点 0 拖至与节点 1 完全重合，则 `visibleSegments == nil`，`producesRealNode == false` 并自动夹回合法邻位，绝不产零长度幽灵线。

---

### D165　契约与迁移状态

- **`CONTRACT_VERSION` 维持 `"1.15"`，不变。**
- **`PRAGMA user_version` 维持 `8`，无任何 DB 迁移，`m01-schema-versioning-contract.md` 矩阵与 bump 记录不动。**
- **依据**（沿 P1c-1A D114、P1c-4 D153）：
  1. `.polyline` 自 `1.11` 起已声明在 `DrawingToolType` 中（`Models.swift:39`），不扩展值域；
  2. 不新增任何 `DrawingObject` / `DrawingAnchor` / `DrawingDefaultStyle` 持久化字段或 DDL 列；`isPolylineDraftActive`、`pendingRedoAnchors`、`selectedNodeIndex` 均为纯瞬态 UI 状态，绝不落盘；
  3. 不改写既有持久化 key 的语义，N 锚折线复用既有 `anchors` JSON 数组列。

---

## 2. 本片范围边界（做 / 不做）与并行隔离禁区

### 2.1 做
1. `PolylineTool`（N ≥ 2 锚、分段裁剪、render / hitTest / isVisible 同源、忽略 `isSelected`、复用线宽/虚线）。
2. `DefaultDrawingInputController.shouldCommit` 区分固定锚与不定锚工具（D159）。
3. 四处登记扩为 5 工具 `[.horizontal, .trend, .channel, .rect, .polyline]` + `DrawingTypeOverlay` 第 5 图标（`Canvas` 折线图标）。
4. `DrawingSession` 第二套独立撤销栈（`isPolylineDraftActive` + `pendingRedoAnchors` + `undoPendingAnchor` / `redoPendingAnchor`）及 `TrainingEngine.restoreDrawingSessionAfterPeriodChange` 零锚切周期清理。
5. `DrawingEditRouter` 折线草稿路由 + `PolylineDraftBottomBar` 4 键底栏（等高）+ `TrainingView` 画制中样式面板隐藏与底栏切换。
6. `DrawingSession.selectedNodeIndex` + `DrawingNodeRenderer` 同色系外环靶标（Q20）+ `DrawingEditRouter.handleSelectTap` 节点优先命中。
7. `TrainingEngine.removeDrawingAnchor` + `DrawingEditRouter.deleteSelectedNode` / `shouldOfferSingleNodeDelete` + `TrainingView` 删折线三选一弹窗。
8. P1c-6-N1 ~ N12、Q14 双半、Q20、Q21（多节点 + 混合在屏/出屏原下标）、§8 三组举证（N=2/3/7 零迁移往返、同周期不变量、三路径持久化）、既有守卫与 Catalyst 基线同步。

### 2.2 不做
- ⛔ **P2–P6**：不做黄金率（`golden`）、波浪尺（`wave`）、周期线（`cycle`）、斐波那契（`fib`）、时间尺（`timeRuler`）、文字标注（`text`）、局部放大镜与吸附（P4）、复盘集成（P5）、主页全局画线设置（P6）。
- ⛔ **禁止复活 `selectionRGBA`**（Q20），不得在任何节点或线选中渲染中改用蓝色高亮描边。
- ⛔ **不做橡皮筋虚线预览**（D106）。
- ⛔ **不做 `CONTRACT_VERSION` bump / DB 迁移**（D165）。

### 2.3 并行隔离禁区（轨道 B / C / D 占用）
- 不得修改 `backend/**`、`docs/runbooks/**`；
- 不得修改 `DefaultTrainingSetReader.swift`、`PreviewTrainingSetReader.swift`、`DefaultZipExtractor.swift`、`DownloadAcceptanceRunner.swift`、`Models.swift` 中的 `CONTRACT_VERSION`。

---

## 3. 既有测试与源码守卫同步清单

以下既有测试/守卫显式钉死「4 工具集」「`.polyline` 未实现」「5 键底栏/三元面板可见性」「11 处 `drawings` 写入」「普通删除确认」等旧前提，本片落地时须按本表同步更新，严禁静默绕过或删除守卫内核：

| # | 文件（`ios/Contracts/Tests/` 起） | 现断言内容 | 本片翻新后的断言 |
|---|---|---|---|
| 1 | `KlineTrainerContractsTests/Drawing/DrawingToolTypeCaseIterableTests.swift` | `implemented == [.horizontal, .trend, .channel, .rect]` | 更新为 `[.horizontal, .trend, .channel, .rect, .polyline]` |
| 2 | `KlineTrainerContractsTests/Drawing/DrawingUndoStackTests.swift` | `:221-222` 用 `.polyline` 测 `beginDrawingSession` 未实现早退 | 未实现桩改用 `.golden`（前提断言 `!DrawingToolType.implemented.contains(.golden)`） |
| 3 | `KlineTrainerContractsTests/Drawing/DrawingToolStyleMatrixTests.swift` | 表内 4 工具、表外 9 工具（`9*3==27`, `9*12==108`） | 更新为表内 5 工具、表外 8 工具（`8*3==24`, `8*12==96`），单独对 `.polyline` 逐格断言：`renderableLineSubType` 全 `true`、`uiLineSubTypeEnabled` 全 `false`、`labelModeEnabled` 12 格全 `false`、`hasAnyEnabledLabelMode(.polyline) == false` |
| 4 | `KlineTrainerContractsTests/Drawing/DrawingObjectStyleEditTests.swift` | 用 `.polyline` 作为未实现/未注册工具 | 未实现/未注册桩改用 `.golden`；同步验证 `.polyline` 为 `isEditableToolType == true`、`.labelMode` 归一为 `.hidden` |
| 5 | `KlineTrainerContractsTests/Drawing/DrawingNodeGeometryTests.swift` | `toolsWithNodes == 4 工具`；`unregisteredToolHasNoNodes` 用 `.polyline` | 更新为 5 工具全集；未登记桩改用 `.golden`；另补 `.polyline` 2/3/5 锚与出屏混合下标测试（Q21） |
| 6 | `KlineTrainerContractsTests/Drawing/DrawingDefaultStyleSanitizeTests.swift` | 用 `.polyline` 测表外工具保留原 `labelMode` | 未注册桩改用 `.golden`；`.polyline` 保留 `.segment` 且将 `.left` 归一为 `.hidden` |
| 7 | `KlineTrainerContractsTests/Drawing/DrawingEditDurabilityGateTests.swift` | `unimplementedToolLineIsPreservedNotEditable` 与 `L8` 用 `.polyline` | 未实现桩改用 `.golden`；`L8` 中追加 `.polyline` 已注册且可命中校验 |
| 8 | `KlineTrainerContractsTests/Drawing/DrawingEditRouterTests.swift` | `:343-356` 用 `.polyline` 测未实现工具不可编辑 | 改用 `.golden` 保持同语义 |
| 9 | `KlineTrainerContractsTests/Drawing/NodeDragPreconditionsTests.swift` | `:117` 用 `.polyline` 测未实现工具 | 改用 `.golden` 保持同语义 |
| 10 | `KlineTrainerContractsTests/Drawing/UpdateDrawingAnchorTests.swift` | `:177-192` 用 `.polyline` 测 `updateDrawingAnchor` 拒绝 | 改用 `.golden` 保持同语义 |
| 11 | `KlineTrainerContractsTests/Drawing/DefaultDrawingInputControllerTests.swift` | `:119-132` 断言未实现 `.polyline` 恒 `false` | 区分固定锚（2/3 锚自动提交）、不定锚 `.polyline`（2/3/5 锚 `shouldCommit == false`）与未实现 `.golden`（恒 `false`） |
| 12 | `KlineTrainerContractsTests/Drawing/TrendLineEditRouterTests.swift` | 四集等价 4 工具；未实现桩 `.polyline` | 四集等价更新为 5 工具；未实现桩改 `.golden` |
| 13 | `KlineTrainerContractsTests/Drawing/DrawingLabelLayoutTests.swift` | 未显式覆盖 `.polyline` | 追加 `.polyline` 在 `.left/.right/.show` 下 `labelContent == nil`（Q10 / D150） |
| 14 | `KlineTrainerContractsTests/TrainingEngineDrawingSessionTests.swift` | `:368, 384, 1150` 用 `.polyline` 作为未实现工具 | 改用 `.golden` 保持 fail-closed 契约 |
| 15 | `KlineTrainerContractsTests/Render/ChartContainerViewDrawingSessionTests.swift` | `:81-112` 用 `.polyline` 模拟未实现多锚占位工具 | 未实现占位改用 `.golden`（保留原丢 pending 语义）；另补 `.polyline` 逐锚落点 + 临时 4 键完成后提交测试 |
| 16 | `KlineTrainerContractsTests/Render/KLineViewCompileTests.swift` | `:46` 断言 `KLineView.drawingTools[.polyline] == nil` | 翻转为断言 `.polyline` 已注册在 `KLineView.drawingTools` 中，而未实现 `.golden` 仍为 `nil` |
| 17 | `KlineTrainerContractsTests/Drawing/DrawingUndoSourceGuardTests.swift` | U-G4 钉死 8 个函数合计 **11** 处 `drawings` 写入 | 加入 `"removeDrawingAnchor": 1`，总计更新为 **12**（`+1`） |
| 18 | `KlineTrainerContractsTests/Drawing/DrawingAutoSelectSourceGuardTests.swift` | G5 钉死 `setSelection(id:` 唯一调用点在 `ChartContainerView.swift` | 更新为唯一调用点在 `Drawing/DrawingEditRouter.swift`（`handleSelectTap` 收口处），并同步断言 `ChartContainerView` 走 `DrawingEditRouter.handleSelectTap(` |
| 19 | `KlineTrainerContractsTests/Drawing/DrawingSessionSourceGuardTests.swift` | mutator 非 public 清单；G5 订阅读取清单（`pendingAnchors` 等 5 项） | mutator 清单补 `undoPendingAnchor(` / `redoPendingAnchor(` / `setSelectedNodeIndex(` / `clearSelectedNode(`；G5 订阅读取清单在 `guard bounds.width > 0` 之前追加 `isPolylineDraftActive` 与 `selectedNodeIndex` |
| 20 | `KlineTrainerContractsTests/Render/DrawingInteractionUISourceGuardTests.swift` | `:110` 全文件计 `DrawingModeBar.swift` `Button` 恰 5；`:181-185` 要求 `onDelete: { confirmingDeleteDrawing = true }` 与 `deleteSelected(` 仅 1 处；`:325-340` G4b 钉死 `stylePanelWillBeVisible` 三元合取 | **按 struct 体切分重扫**（仿 `DrawingTapHitShieldTests.extractBody` 先例，禁止全文件合并改数）：`DrawingBottomBar` 体内 `Button` 恰 5、`PolylineDraftBottomBar` 体内 `Button` 恰 4（均钉 `BottomBarMetrics.height`）并验证 `TrainingView` 4 键与 `DrawingEditRouter` 接线；`:181-185` 更新为按 `shouldOfferSingleNodeDelete` 分流两确认框（`deleteSelected(` 恰 2 处、`deleteSelectedNode(` 恰 1 处）；G4b 更新为精确比对四元合取 `showsTradeButtons && isDrawingActive && typeRowExpanded && !DrawingEditRouter.isPolylineDraftActive(engine: engine)` |
| 21 | `KlineTrainerContractsTests/Render/DrawingStylePanelSourceGuardTests.swift` | `:304-327` 用固定切片端点检查三个生命周期 `onChange` 调 `syncPanelShields()` | 新 `.onChange(of: engine.drawingSession.isPolylineDraftActive)` 置于 `.onChange(of: stylePanelPosition)` 之后、`.onChange(of: engine.tick.globalTickIndex)` 之前；守卫的 `positionChain` 终点锚改为 `.onChange(of: engine.drawingSession.isPolylineDraftActive)`，并追加第 4 条 `polylineDraftChain`（到 `.onChange(of: engine.tick.globalTickIndex)`）同样校验 `syncPanelShields()` 与无直接 `setStylePanelVisible(true)` |
| 22 | `KlineTrainerContractsTests/Render/TrainingViewShellSourceGuardTests.swift` | `:40-42` `DrawingBottomBar(` 在 `if isDrawingActive {` 后 120 字符内；`:54-65` 三个底栏钉 `BottomBarMetrics.height` | `:40-42` 扩展窗口/锚定 `PolylineDraftBottomBar(` 与 `DrawingBottomBar(` 同在 `if isDrawingActive {` 分支内；`:54-65` 验证 `PolylineDraftBottomBar` 同样钉 `BottomBarMetrics.height` |
| 23 | `KlineTrainerContractsTests/Render/DrawingTapHitShieldTests.swift` | `:139` 字面匹配旧三元合取；`:182` 检查 4 个工具标签；`:341-435` 测罩体屏蔽 | `:139` 同步为四元合取；`:182` 追加 `.accessibilityLabel("折线")` 并验证 `PolylineDraftBottomBar` 四键标签 |
| 24 | `KlineTrainerContractsTests/Render/DrawingBottomBarHeightTests.swift` | 测 3 个底栏在 390pt/430pt 等高 | 扩为 4 个底栏（加入 `PolylineDraftBottomBar`）在 390pt/430pt 全部等高（`≤ 0.5pt`） |

---

## 4. 必须存在的测试与验证矩阵

> **反假绿纪律**：每条测试必须先问「如果被测行为根本没发生，该断言是否一定变红」，禁止只写恒真断言或只测单侧。

### 4.1 上游点名测试 P1c-6-N1 ~ N12

| # | 测试名与核心断言 | 层 | 反假绿自检（缺一不可） |
|---|---|---|---|
| **P1c-6-N1** | **D106 逐点验证**：`.polyline` 落第 1 锚 → `marks.count == 1, segments.count == 0`；落第 2 锚 → `marks.count == 2, segments.count == 1`；落第 3 锚 → `marks.count == 3, segments.count == 2`；且全程 `drawings.isEmpty` | host + Catalyst | 每一步必须同时断言 `marks.count`、`segments.count` 与 `drawings.count == 0` |
| **P1c-6-N2** | **两套撤销互不串味**：先画一条水平线 `L0`（主栈压入 `.inserted(L0)`）→ 切 `.polyline` 落 3 锚 → 点 `[回退]` 2 次再 `[前进]` 1 次 → 断言 `drawings` 仍只有 `L0`、`drawingUndoEntryForTesting` 与回退前逐字段一致、`canUndoDrawing == true`、`canRedoDrawing == false`；再完成折线 `P1`（主栈变成 `.inserted(P1)`）→ 点主底栏 ↩ → 撤掉的是整条 `P1`，不是 `P1` 末锚，且 `pendingRedoAnchors` 仍为空 | host | 必须双向都测（画制操作不污染主栈 + 完成折线后主栈 ↩ 撤整条不进锚点栈） |
| **P1c-6-N3** | **回退到零锚（Q4 = 1A）**：落 2 锚 → 连点 `[回退]` 2 次到 0 锚 → 断言 `pendingAnchors.isEmpty`、`isPolylineDraftActive == true`、`canUndoPolylineAnchor == false`、`canFinishPolyline == false`、`canRedoPolylineAnchor == true`；再点 `[前进]` → 恢复第 1 锚且 `pendingAnchorPanel` 归属原面板 | host | 断言 0 锚状态下 `[回退]`/`[完成]` 均 false 而 `[前进]` 仍 true 且真的能恢复到第 1 锚 |
| **P1c-6-N4** | **前进的失效时机**：落 3 锚 → `[回退]` 2 次（`canRedoPolylineAnchor == true`, `pendingRedoAnchors.count == 2`）→ 再在图上落 1 个新锚 `A_new` → 断言 `pendingRedoAnchors.isEmpty`、`canRedoPolylineAnchor == false`、且 `redoPolylineAnchor` 返回 `false`、`pendingAnchors == [A0, A_new]` | host | 必须同时验证 `canRedoPolylineAnchor == false` 与调用 `redoPolylineAnchor` 无效，防「置灰但栈未清」 |
| **P1c-6-N5** | **取消划线**：已有 `L0` → `.polyline` 落 2 锚（`isPolylineDraftActive == true`）→ `cancelPolylineDraft` → 断言 `pendingAnchors.isEmpty`、`pendingRedoAnchors.isEmpty`、`isPolylineDraftActive == false`、`drawings == [L0]`、`drawingModeActive == true`、`activeDrawingTool == .polyline` | host | 必须验证前进栈也一起清零、已完成的 `L0` 未丢、且保持在画线模式连续可画 |
| **P1c-6-N6** | **完成划线的最小锚数（Q5 = 2A）**：0 锚与仅落 1 锚时 `canFinishPolyline == false`，调用 `finishPolylineDraft` 返回 `false`、`drawings` 无新增、第 1 锚原样保留且仍处于 `isPolylineDraftActive == true`；另测 2 锚完全重合时 `finishPolylineDraft` 走 `isDrawingVisible == false` fail-closed 拒交并收尾（不落单点幽灵线） | host | 分开覆盖「1 锚保留继续画」与「2 锚重合不落幽灵线」两档 |
| **P1c-6-N7** | **删单节点后自动重连**：5 锚折线 `P = [A0, A1, A2, A3, A4]` → 选中 `P` → 点节点 `2`（`selectedNodeIndex == 2`）→ 确认 `shouldOfferSingleNodeDelete == true` → 调 `deleteSelectedNode` → 断言 `anchors == [A0, A1, A3, A4]`（4 节点 3 段），且对 `A1` 与 `A3` 连线中点 `hitTest == true`、对原 `A2` 离新线 > 8pt 处 `hitTest == false`、`selectedNodeIndex == nil` | host | 既测节点重连线段（`A1–A3` 中点命中）又测原折点脱离 |
| **P1c-6-N8** | **删单节点可撤销到原下标**：接 N7 删掉 `A2` 后 → 调 `DrawingEditRouter.undo` → 断言 `drawings[idx].anchors == [A0, A1, A2, A3, A4]`（`A2` 精确回到下标 2，**不是追加到末尾**）；再调 `redo` → `anchors == [A0, A1, A3, A4]`；且 `selectedNodeIndex == nil` | host | 必须逐索引比对 `[0...4]`（防 append 到末尾的假绿） |
| **P1c-6-N9** | **删到只剩 2 个节点（3A）**：2 锚折线选中后即使人造或尝试选中节点 0 → `shouldOfferSingleNodeDelete == false`、`canDeleteSelectedNode == false`、`removeDrawingAnchor` 返回 `false`、`anchors.count == 2` 不变；3 锚折线删 1 点变成 2 锚后再次点选节点尝试删点同样被拒；但走普通 `deleteSelected` 可整条删除并用 ↩ 恢复 | host | 引擎 API 级 + Router 级双道断言 `count <= 2` 绝不删成 1 锚 |
| **P1c-6-N9b** | **防删点退化幽灵线守卫（D163.2）**：构造 3 锚退化折线 `[A, B, A]`（首尾同一 `candleIndex` 与同一 `price`、`A != B`），选中中间节点 `B`（`selectedNodeIndex == 1`）后调 `deleteSelectedNode` → 断言返回 `false`、`drawings[0].anchors == [A, B, A]` 原样保留、且 `drawingsRevision` 不递增 | host | 反假绿自检：若删掉 `deleteSelectedNode` 内的 `isDrawingVisible(candidate, mapper:)` 守卫，引擎 `removeDrawingAnchor`（无 mapper）会放行 `[A, A]`，本档必红 |
| **P1c-6-N10** | **没选中节点时 🗑 的行为与拖动清理**：选中 5 锚折线但未点任何节点（`selectedNodeIndex == nil`）→ `deleteButtonEnabled == true` 且 `shouldOfferSingleNodeDelete == false`（走普通二选一）；点中某节点使 `selectedNodeIndex == 2` 后：① 点中同一条折线的非节点线段 → `selectedNodeIndex` 回到 `nil` 且 `shouldOfferSingleNodeDelete` 变回 `false`；② 再次选中节点 `2` 后调用 `beginNodeDrag` → `selectedNodeIndex == nil`（拖动起点环立即消失） | host | 覆盖「初选线无节点」「点线段清除节点选中」与「`beginNodeDrag` 清空 `selectedNodeIndex`」三条路径 |
| **P1c-6-N11** | **底栏换栏退出与切交易安全**：折线落 2 锚进入 `isPolylineDraftActive == true`（`stylePanelWillBeVisible == false`）后分别测试：① `endDrawingSessionIfActive()`（退出画线 / 切回交易）→ `isPolylineDraftActive == false`、`pendingAnchors.isEmpty`、`pendingRedoAnchors.isEmpty`；② `selectOrToggleTool(.horizontal)`（换工具）→ 同清；③ `selectOrToggleTool(.polyline)`（同工具切 `.select`）→ 同清；④ 切周期 → 同清 | host | 覆盖全部 4 条退出 4 键态路径，确保永不卡死在 4 键 |
| **P1c-6-N12** | **§8 三组举证（polyline 分量）**：① **零迁移往返（N = 2, 3, 7）**：分别构造 2、3、7 锚折线经 `finalize`（`insertRecord`/`loadRecordBundle`）、`pending`（`pending_training` & `pending_replay`）、`review`（`appendReviewDrawing`/`saveWorking`/`commitSaved`/`loadArchive`）三条路径存→读→深度相等往返，逐锚断言 `period / candleIndex / price` 与全部样式字段；② **同周期不变量**：用 **`TrainingEngineInteractionTests.engineMultiPeriod()` + `.toSmaller`**（严禁 `preview()`），在 `.polyline` 落 1 锚及「落 1 锚后 `[回退]` 到 0 锚」两种场景分别切周期 → 断言 `upperPanel.period` 真从 `.m60` 切到 `.m15`、`pendingAnchors.isEmpty`、`pendingRedoAnchors.isEmpty`、`isPolylineDraftActive == false`、且之后点 `redoPolylineAnchor` 返 `false`（不复活旧周期锚） | host + persistence | 覆盖 N=2/3/7 三档与三条持久化路径；明确校验切周期前后的 `upperPanel.period` 与 0 锚切周期防复活 |

### 4.2 Q14 / Q20 / Q21 / 退化与 UIKit 渲染测试

- **Q14（折线无线型子类双半测试）**：
  - 半边 A：`defaultStyle.lineSubType` 分别设 `.straight` / `.ray` / `.segment` 下，`.polyline` 落 2 锚完成均成功入库、渲染按段连接不延伸、可改色/粗细/线样式/加解锁/删节点/删整条，且修改折线样式不污染规范 `defaultStyle.lineSubType` 或 `labelMode`；
  - 半边 B：`uiLineSubTypeEnabled(_, toolType: .polyline)` 3 档全 `false`，`uiLabelModeEnabled(_, _, toolType: .polyline)` 12 格全 `false`，`hasAnyEnabledLabelMode(.polyline) == false`，`renderableLineSubType` 全 `true`。
- **Q20（节点选中态严禁复活 `selectionRGBA`）**：
  - 像素渲染测试（host `CGContext` bitmap）：选中一条红色 3 锚 `.polyline` 并设 `selectedNodeIndex = 1` → ① 折线像素保持红色（绝非蓝）；② 节点 `0`、`2` 为纯黑实心圆（夜间纯白），外围 `2pt` 外环位置透明；③ 节点 `1` 除中心实心圆外，外环位置出现纯黑/夜纯白像素（无蓝色通道）。
  - 源码守卫：全 `Sources/` 零 `selectionRGBA`。
- **Q21（折线多节点投影 + 近邻歧义 + 混合在屏/出屏原下标）**：
  - 3 锚与 5 锚 `.polyline` 的 `marks` 逐个等于 `indexToX` / `priceToY`；
  - 两节点相距 4pt（均 ≤ 11pt）时靠近谁命中谁、等距取原下标较小者；
  - `[offscreenA0, onscreenA1, onscreenA2]` 混合折线：`marks` 为 `[.proxy(0), .real(1), .real(2)]`，点击 `A1` 处 `hitTestNode` 必须返回原下标 `1`（非 `0`），结合 `handleSelectTap` 设 `selectedNodeIndex = 1` 并删除后，`anchors == [offscreenA0, onscreenA2]`。
- **UIKit-gated 渲染与交互测试**（须同步 Catalyst 4 处基线）：
  - `DrawDrawingsDispatchTests`：新增 `PolylineTool` 亮/暗多段像素渲染测试、`DrawingNodeRenderer` 带 `selectedNodeIndex` 靶环渲染测试、`DrawingTypeOverlay(activeTool: .polyline, ...)` 与 `PolylineDraftBottomBar(...)` 实例化校验；
  - `DrawingBottomBarHeightTests`：新增 `PolylineDraftBottomBar` 390pt/430pt 等高断言；
  - `DrawingTapHitShieldTests`：新增 **5A 行为证据测试**——经 `ChartPanelsContainer` 壳渲染（初始 `stylePanelVisible == true`，两面板有 `.rect` 盾）→ 模拟折线落第 1 锚进入草稿态（`stylePanelVisible` 随 `isPolylineDraftActive` 切 `false` 并刷新渲染/生命周期清盾）→ 断言 `session.shield` 为空、原本被样式面板遮挡坐标处的图表 tap 放行可继续落第 2 锚；随后完成折线退出 4 键态（`stylePanelVisible` 恢复 `true`）→ 断言两面板先经 `setStylePanelVisible(true)` 回 `.pending` 并在 `ChartPanelsContainer` 布局收敛后重新装上 `.rect` 盾；
  - `ChartContainerViewDrawingSessionTests`：端到端模拟 `.polyline` 逐点落 3 锚（不自动提交）→ `finishPolylineDraft` 提交并自动选中 → 再点节点选中 → 删单点 → 主撤销恢复。

### 4.3 三项 iOS 验证门（实施阶段执行）

1. **Host `swift test`**（修改 `@Observable DrawingSession` 存储属性后须先 `rm -rf ios/Contracts/.build` 再跑）：
   `TMPDIR=/tmp CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache swift test --disable-sandbox --package-path ios/Contracts`（同时校验 Swift Testing 与 XCTest 汇总 `Executed N tests, with 0 failures` 及零编译 `error:`）。
2. **Mac Catalyst `xcodebuild test`（冷构建）与闸门同步**：
   - 使用 `mktemp -d` 独立 `-derivedDataPath` 运行 `-only-testing:KlineTrainerContractsTests`；
   - 按 `uikit-expected-tests.py` 更新 `.github/scripts/catalyst-uikit-baseline.txt`、并同步 `catalyst-total-baseline.txt`、`fixtures/pass-main-current.log`、`fixtures/all-passed.tests.json` 与 `catalyst-gate.test.sh`；
   - 跑通 `bash .github/scripts/catalyst-gate.sh <log>` 与 `bash .github/scripts/catalyst-gate.test.sh`。
3. **iOS app `build-for-running`**：
   `xcodebuild build -project ios/KlineTrainer/KlineTrainer.xcodeproj -scheme KlineTrainer -destination 'generic/platform=iOS Simulator' -derivedDataPath "$APP_DD" CODE_SIGNING_ALLOWED=NO` 验证 `** BUILD SUCCEEDED **`。

---

## 5. L2 独立 Spec Review 记录（`review-routing` V1.7.1）

```text
Review: Spec Review / docs/superpowers/specs/2026-12-02-drawing-tools-P1c-6-polyline-design.md
Tier: L2
Reviewer requested: omp / opencode-go / glm-5.3 / high
Runtime observed: provider=opencode-go, model=glm-5.3, stopReason=stop, effort=not independently observable
Reason: W3 必需 Spec Review 门；涵盖不定锚状态机、第二套独立撤销栈、底栏换栏、节点选中态与删单节点引擎写入面
Outcome: PASS（第 1 轮 CHANGES_REQUIRED：3 Major + 4 Minor + 1 Suggestion 已逐条闭环；第 2 轮 PASS，0 Critical/Major，仅 1 条非阻塞 Minor 用词建议并在入库前随手修净）
Rounds: 2 / 3 / 6
Failed invocations: 0
Fallback / escalation: none
Budget extensions: none
Unresolved blockers: none
```

