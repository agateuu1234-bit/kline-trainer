# 划线工具扩充 · P1c 第 4 片 spec：多锚落点泛化 + 趋势线

- **上游母 spec**：`docs/superpowers/specs/2026-07-04-drawing-tools-expansion-design.md`（D1–D22；§3.1、§5.0、§5.2）
- **上游 P1c 拆分补充**：`docs/superpowers/specs/2026-08-25-drawing-tools-P1c-split-addendum.md`（D104–D111；§5 第 4 片、§8 三组举证）
- **上游 P1c 第 1 片 spec**：`docs/superpowers/specs/2026-08-30-drawing-tools-P1c-1A-tool-matrix-design.md`（D112–D120；§8 Q8 / Q10 / Q12 / Q14–Q18）
- **上游 P1c 第 2 片 spec**：`docs/superpowers/specs/2026-09-21-drawing-tools-P1c-2-nodes-design.md`（D121–D133；§11 Q21 / Q23 / Q24）
- **直接前序 · P1c 第 3 片 spec**：`docs/superpowers/specs/2026-09-28-drawing-tools-P1c-3-node-drag-design.md`（D134–D144）
- **本 spec 新增决策编号：D145–D156。**

**基线**：`origin/main` @ `bcbe6a1b`（2026-11-27，PR #206 / #208 合入第 3 片、PR #179 / #210 / #211 收口 CI 与契约检查后）。
`CONTRACT_VERSION = "1.15"`，`PRAGMA user_version = 8`，Catalyst 基线：总数 **2034**、UIKit-gated **103** 行。

> **上游状态说明**：P1c-1B 已由 D113 取消；第 1 片 §8-Q13（`结算入账失败` 弹窗诚实退出）已随 `2026-09-01-finalize-alert-truthful-exit.md` 独立闭环。本片是六片依赖链 `1 → 2 → 3 → 4 → 5 → 6` 的**第 4 片**，承接第 1 片、第 2 片交接给本片的全部 11 项议题（Q8 / Q10 / Q12 / Q14 / Q15 / Q16 / Q17 / Q18 / Q21 / Q23 / Q24）。

---

## 0. 本片是什么与方案比选

**一句话**：消灭全仓遗留的「水平线专属耦合」，让「点两下才成一条线」的多锚落点与画制中间态完整成立，并用 `TrendLineTool`（直线 / 射线 / 线段）把样式面板、持久化、选中、拖动与类型行切工具整套泛化链路跑通。

### 核心方案选型（针对跨工具默认样式冲突 Q17 + Q18）

在正式设计前，对第 1 片 §8 遗留的「跨工具共享默认样式冲突（Q17 + Q18）」评估过两条路线：

| 方案 | 做法 | 优点 | 缺点 / 决定 |
|---|---|---|---|
| **方案 A（采纳）** | **持久化解码对工具中立 + 使用/显示时按当前工具投影，不改写规范值**：`DrawingDefaultStyleColumn.decode` 仅夹取 `thicknessRange`，保留原始 `lineSubType`/`labelMode`；`session.defaultStyle` 原样保存规范值；仅在 `DrawingSession.commitPending`（落线造对象）与 `DrawingEditRouter.panelStyle`（面板回显）按当前工具投影 `sanitized(for: tool)`，不写回 `session.defaultStyle`。 | 零持久化格式改动、**零 DB 迁移、不 bump `CONTRACT_VERSION`**；天然同时满足 Q18 的 R-A（切工具第 1 下就画得出）与 R-B（切回趋势线 / autosave / resume / 撤销重做都不丢失 `.segment`）。 | 选择「趋势线设 `.segment` → 切到水平线」时，水平线实际落出与回显的是投影后的 `.straight`，而 `defaultStyle` 规范值仍保为 `.segment`（面板内可点回「直线/射线」覆盖规范值）。属预期设计语义，已与第 1 片 §8-Q18 备选 (ii) 对齐。 |
| **方案 B（本片不采）** | 按工具分存默认样式 `[DrawingToolType: DrawingDefaultStyle]` + 持久化当前激活工具 + `DrawingDefaultStyleDelta` 携带工具身份。 | 每个工具完全独立记忆样式。 | 必须修改 `pending_training` / `pending_replay` 列语义与 `DrawingUndoEntry` 结构，必然触发 `CONTRACT_VERSION` bump（违反 D8「避免多次 bump」），且与规划在 **P6（主页全局画线设置）** 的跨局每工具默认模型高度重叠。 |

**结论**：采纳 **方案 A**（工具中立解码 + 使用/显示投影，规范值不改写），并配合本片 D148「当工具无任何可用标注时，切换线型子类不改写 `defaultStyle.labelMode`」完成完整闭环。

---

## 1. 决策（D145–D156）

### D145　跨平台工具注册表 `DrawingToolRegistry`（收口 Q12 + Q16 + 保持 D40 同源）

将目前仅存在于 `#if canImport(UIKit)` 文件 `Render/KLineView.swift:67` 的工具字典提升为**无 UIKit 依赖的跨平台单一真相**：

1. 新增跨平台文件 `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingToolRegistry.swift`（仅 `import CoreGraphics`）：
   - `@MainActor enum DrawingToolRegistry`
   - `static let tools: [DrawingToolType: any DrawingTool] = [.horizontal: HorizontalLineTool(), .trend: TrendLineTool()]`
2. `KLineView.drawingTools`（`Render/KLineView.swift:67`）改为只读转发：`static var drawingTools: [DrawingToolType: any DrawingTool] { DrawingToolRegistry.tools }`，保持 D40 渲染与 `DrawingHitTester` 共享同一注册表，零重复表。
3. **Q12（消除 `minAnchors` 重复表）**：
   - 删除 `DefaultDrawingInputController.minAnchors(for:)`（`Drawing/DefaultDrawingInputController.swift:42-48`）。
   - `DefaultDrawingInputController.shouldCommit(current:tool:)` 改为：
     ```swift
     guard DrawingToolType.implemented.contains(tool),
           let impl = DrawingToolRegistry.tools[tool] else { return false }
     return current.count >= impl.requiredAnchors.lowerBound
     ```
   - ⛔ **严守 D119**：绝不把锚数放进 `DrawingStyleAvailability.styleRules`；`DrawingTool.requiredAnchors` 是唯一真相。
4. **Q16（消除 `DrawingEditRouter` 三处水平线专属几何）**：
   - `DrawingEditRouter.swift` 的三处 `HorizontalLineTool.visibleGeometry(for:mapper:) != nil`（`:50`、`selectionGeometryVisible`；`:249`、`applyStyle`；`:382`、`commitPendingAndSelect`）统一改为私有 helper：
     ```swift
     private static func isDrawingVisible(_ drawing: DrawingObject, mapper: CoordinateMapper) -> Bool {
         guard let tool = DrawingToolRegistry.tools[drawing.toolType] else { return false }
         return tool.isVisible(drawing: drawing, mapper: mapper)
     }
     ```
   - **关键约束（维持 `DrawingEditRouter.commitPendingAndSelect` 既有语义）**：`:382` 处仍消费调用方传入的 `mapper`（本次 tap 现算），`:50` 仍读 `session.viewportMapper(for: panel)`，`:249` 仍用 `old.withStyle(style)` 造 `candidate` 后再判 `isDrawingVisible(candidate, mapper: mapper)`，**不得混用两个 mapper**。
5. **四集等价不变量**（由源码/单元测试钉死，第 5/6 片同步扩展，直到 P2 无节点工具接入再调整 `toolsWithNodes`）：
   - `DrawingToolType.implemented == Set(DrawingToolRegistry.tools.keys) == DrawingStyleAvailability.toolsWithStyleMatrix == DrawingNodeGeometry.toolsWithNodes == [.horizontal, .trend]`

---

### D146　`TrendLineTool`：2 锚几何、Liang-Barsky 统一裁剪、退化与命中语义

新增跨平台文件 `ios/Contracts/Sources/KlineTrainerContracts/Drawing/TrendLineTool.swift`（仅 `import CoreGraphics`，`@MainActor public struct TrendLineTool: DrawingTool`）：

1. **协议契约**：
   - `public static var type: DrawingToolType { .trend }`
   - `public var requiredAnchors: ClosedRange<Int> { 2...2 }`
   - `private static let hitTolerance: CGFloat = 8`（与水平线一致）
2. **统一可见线段纯函数（render / hitTest / isVisible 三者唯一共用，D131）**：
   - `nonisolated static func visibleSegment(for drawing: DrawingObject, mapper: CoordinateMapper) -> (start: CGPoint, end: CGPoint)?`
   - **前置校验（fail-closed）**：
     - 至少 2 个锚点：`guard drawing.anchors.count >= 2 else { return nil }`，取 `a0 = drawing.anchors[0]`、`a1 = drawing.anchors[1]`（与 D132 第 1 条 `maxAnchors == 2` 严格一致）。
     - `Int` 减法溢出与有限性守卫：对 `a0.candleIndex`、`a1.candleIndex` 先执行 `.subtractingReportingOverflow(mapper.viewport.startIndex)`；任一溢出 → `nil`。算得 `p1 = CGPoint(x: mapper.indexToX(a0.candleIndex), y: mapper.priceToY(a0.price))`、`p2 = CGPoint(x: mapper.indexToX(a1.candleIndex), y: mapper.priceToY(a1.price))` 后校验 `p1.x.isFinite && p1.y.isFinite && p2.x.isFinite && p2.y.isFinite`，否则 → `nil`。
     - 计算 `dx = p2.x - p1.x`、`dy = p2.y - p1.y`。**两点完全重合**（`dx == 0 && dy == 0`）→ fail-closed 返回 `nil`（防止落出零长度幽灵线，也防止拖锚点 0 重合到锚点 1 时留下退化线：`DrawingNodeDrag.producesRealNode` 会因 `isVisible == false` 返回 `false` 并夹至最近合法邻位或拒提交）。
   - **Liang-Barsky 参数化裁剪**（参数方程 $P(t) = p_1 + t \cdot (p_2 - p_1)$，裁剪窗口 `frame = mapper.viewport.mainChartFrame`，空窗口 `frame.width <= 0 || frame.height <= 0` 直接返回 `nil`）：
     - 初始参数区间按 `drawing.lineSubType` 设定：
       - `.segment`：$t_0 = 0,\; t_1 = 1$（仅 p1 到 p2 之间）；
       - `.ray`：$t_0 = 0,\; t_1 = +\infty$（从 p1 出发穿过 p2 无限延至边界——无论 p2 在 p1 右侧、左侧还是同 K 线正上/正下方，均统一处理，无除零特判）；
       - `.straight`：$t_0 = -\infty,\; t_1 = +\infty$（过 p1、p2 向两端无限延伸至主图边界）。
     - 分别对 $x_{\min}, x_{\max}, y_{\min}, y_{\max}$ 四条半平面不等式收缩 $[t_0, t_1]$；当方向分量为 0 且起点严格在区间外时直接判空返回 `nil`。
     - **零长度/切角退化**：若裁剪后 $t_0 \ge t_1$（完全在主图外，或仅在角点处相切单点）→ 返回 `nil`。
     - 返回 `(start: p1 + t0 * (p2 - p1), end: p1 + t1 * (p2 - p1))`。
3. **渲染复用（遵守 G5b 与 D108）**：
   - `render(ctx:mapper:drawing:scheme:isSelected:)` 调用 `Self.visibleSegment(for: drawing, mapper: mapper)`，描边色取 `DrawingColorResolver.resolve(drawing.colorToken, scheme: scheme)`（不因 `isSelected` 变蓝，D108），线宽与虚线**直接复用** `HorizontalLineTool.lineWidth(forThickness: drawing.thickness)` 与 `HorizontalLineTool.dashPattern(for: drawing.lineStyle)`（确保 `DrawingStylePanelSourceGuardTests.swift:379-380` 既有的 `thicknessRange` 单一真相守卫不引入第二份夹取）。
4. **命中判定（D40 一致性）**：
   - `hitTest(point:mapper:drawing:)` 调用 `Self.visibleSegment(for: drawing, mapper: mapper)`；对裁剪后的屏幕线段 `(start, end)` 计算欧氏点到线段最短距离，返回 `dist <= Self.hitTolerance`。
   - `isVisible(drawing:mapper:)` 返回 `Self.visibleSegment(for: drawing, mapper: mapper) != nil`。

---

### D147　D106 画制中间态渲染（多锚未成形前：已落锚点 + 已落线段，零橡皮筋预览）

1. **渲染态扩充（`Render/KLineRenderState.swift`）**：
   - `KLineRenderState` 新增 `public let pendingAnchors: [DrawingAnchor]` 与 `public let pendingStyle: DrawingDefaultStyle`（`init` 默认 `= []` / `= DrawingDefaultStyle()`，`.empty` 取 `[]` / `DrawingDefaultStyle()`，保持 `Equatable, Sendable` 与既有 caller 源码兼容）。
2. **结构性过滤唯一真相（`Render/RenderStateBuilder.swift`）**：
   - 新增 `@MainActor static func visiblePendingAnchors(engine: TrainingEngine, panel: PanelId) -> [DrawingAnchor]`：
     - 仅当 `session.drawingModeActive && session.mode == .draw && session.pendingAnchorPanel == panel && !session.pendingAnchors.isEmpty` 且 `session.pendingAnchors.allSatisfy { $0.period == panelState.period }` 时返回 `session.pendingAnchors`，否则返回 `[]`。
   - `RenderStateBuilder.make` 将 `visible` 写入 `KLineRenderState.pendingAnchors`，并将 `pendingStyle` 写为 `visible.isEmpty ? DrawingDefaultStyle() : engine.drawingSession.defaultStyle.sanitized(for: engine.drawingSession.activeDrawingTool ?? .horizontal)`。
3. **跨平台纯几何投影 `DrawingPendingGeometry`（`Drawing/DrawingPendingGeometry.swift`，CoreGraphics-only，host 全覆盖）**：
   - 提供 `@MainActor public enum DrawingPendingGeometry`，复用 `DrawingNodeGeometry` 的同款溢出守卫（`subtractingReportingOverflow`）、有限性检查与主图框边界规则：
     - 仅在主图内的锚点产出 `.real(index: i, at: p)`，左/右越界产出 `.proxy`（绝不把出屏锚点 clamp 为 `.real`，与 D123 一致），y 出界或坐标非有限跳过该点。
     - `segments` 仅当相邻两个已落锚点均在坐标溢出/有限性守卫内时，恒按 `.segment` 语义（仅连接相邻两个已落锚点，不随工具 `lineSubType` 向外做直线/射线延伸，严守 D106 零橡皮筋预览边界）用同套 Liang-Barsky 裁剪生成主图内线段。**1 个 pending 锚点恒输出 `marks.count == 1, segments.count == 0`**，锁定 **D106 / P1c-4-N3（无橡皮筋预览）**。
4. **UIKit 绘制接管（`Render/KLineView+Drawing.swift` + `Render/KLineView.swift`）**：
   - 新增 `drawPendingDrawing(ctx:mapper:pendingAnchors:scheme:colorToken:thickness:lineStyle:)`，先绘制已落线段，再复用 `DrawingNodeRenderer.draw(ctx:marks:scheme:clipTo:)` 画节点圆点（日黑 / 夜白，无描边，D107）。
   - 在 `KLineView.draw(_:)` 中与 `drawSelectionNodes` 同层（在 `drawMarkers` / `drawAxisLabels` 之后、`drawCrosshair` 之前）直接读取 `renderState.pendingAnchors` 与 `renderState.pendingStyle`（`colorToken` / `thickness` / `lineStyle`）调用，**不给 `KLineView` 新增任何非 `renderState` 输入通道**。
5. **观测订阅与即时刷新（`Render/ChartContainerView.swift`）**：
   - `rebuildRenderState` 中在 `guard bounds.width > 0, bounds.height > 0` **之前**，读取 `_ = engine.drawingSession.pendingAnchors`、`_ = engine.drawingSession.pendingAnchorPanel`、`_ = engine.drawingSession.defaultStyle`、`_ = engine.drawingSession.activeDrawingTool` 与 `_ = engine.drawingSession.mode`（确保切工具、切周期丢 pending 或 pending 挂屏期间改默认样式时，即使无其他状态变也触发重绘）。
   - `handleDrawingTap` 的 `.draw` 分支中，当 `guard inputController.shouldCommit(...)` 为 `false`（第 1 锚落定、等待第 2 锚）前/时，调用 `rebuildRenderState(bounds: view.bounds)` 立即把第 1 锚点刷上屏幕。

---

### D148　UI 灰态独立维度 + `DrawingStyleParams` 三处全面 tool-aware（收口 Q8 + Q14 + Q15）

严格遵守 **D120（线型有效性列 ≠ UI 灰态判据）**，在 `Drawing/DrawingStyleAvailability.swift` 中把 UI 可选性与有效性拆成正交字段：

1. **`ToolStyleRules` 扩充（保持 T2b 守卫不变）**：
   ```swift
   struct ToolStyleRules: Sendable {
       /// 【有效性】数据会不会因该 lineSubType 画不出来而必须拒收（⛔ 严禁接 UI，D120 / T2b）
       let renderableLineSubType: @Sendable (LineSubType) -> Bool
       /// 【UI 灰态】样式面板上该 lineSubType 按钮是否可点（Q14）
       let uiLineSubTypeEnabled: @Sendable (LineSubType) -> Bool
       /// 【UI + 归一化】标注选项可用性与不可用时的 .hidden 归一化
       let labelModeEnabled: @Sendable (LabelMode, LineSubType) -> Bool
   }
   ```
   - `.horizontal` 行：
     `renderableLineSubType: horizontalLineSubTypeEnabled`（直✅ 射✅ 段❌）、
     `uiLineSubTypeEnabled: horizontalLineSubTypeEnabled`（直✅ 射✅ 段❌）、
     `labelModeEnabled: horizontalLabelModeEnabled`
   - `.trend` 行：
     `renderableLineSubType: { _ in true }`（全✅）、
     `uiLineSubTypeEnabled: { _ in true }`（直✅ 射✅ 段✅，母 spec §3.1）、
     `labelModeEnabled: { _, _ in false }`（标注整块灰，母 spec §3.1）
2. **新增公开 tool-aware UI 判据函数（表里未登记工具 fail-closed 为 `false`）**：
   - `public static func uiLineSubTypeEnabled(_ sub: LineSubType, toolType: DrawingToolType) -> Bool`
   - `public static func uiLabelModeEnabled(_ mode: LabelMode, lineSubType: LineSubType, toolType: DrawingToolType) -> Bool`
   - `public static func hasAnyEnabledLabelMode(for toolType: DrawingToolType) -> Bool`
     （回答该工具是否至少支持一个线型下的任意非 `.hidden` 标注：`.horizontal == true`，`.trend == false`）
   - 保留 `horizontalLineSubTypeEnabled`、`horizontalLabelModeEnabled` 与两参 `normalizedLabelMode(current:lineSubType:)` 定义于本文件，确保 `DrawingObjectStyleEditTests` 的 N5 单一真相守卫不破坏；同时 UI 层不再直接调两参横线函数。
3. **当前面板作用域工具解析（`Drawing/DrawingEditRouter.swift`）**：
   - 新增 `static func panelToolType(engine: TrainingEngine) -> DrawingToolType`：
     - 当 `engine.drawingSession.mode == .select`，且 `uniqueSelected(engine: engine)` 返回某条选中线 `d` 时，返回 `d.toolType`（保证选择态点选已有趋势线或水平线时，样式面板严格按该线自身工具置灰）；
     - 否则（`.draw` 连续画线态，或 `.select` + 无选中），返回 `engine.drawingSession.activeDrawingTool ?? .horizontal`。
4. **`DrawingStyleParams` 接线（Q8 + Q14 + Q18-R-B 协同保护）**：
   - `DrawingStyleParams` 新增 `let toolType: DrawingToolType` 参数，由 `TrainingView.chartPanels` → `ChartPanelsContainer` → `DrawingStylePanel` 透传 `DrawingEditRouter.panelToolType(engine: engine)`。
   - **三处改接（逐行对应第 1 片 Q14 表）**：
     - 面板①（原 `:39` 线型组灰态）：`enabled: { DrawingStyleAvailability.uiLineSubTypeEnabled($0, toolType: toolType) }`（**不读 `renderableLineSubType` / `isRenderableSubType`，守 D120**）；
     - 面板②（原 `:46` 切线型后标注归一化）：仅当 `DrawingStyleAvailability.hasAnyEnabledLabelMode(for: toolType)` 为 `true` 时执行
       `$0.labelMode = DrawingStyleAvailability.normalizedLabelMode(current: $0.labelMode, lineSubType: picked, toolType: toolType)`；
       当该工具整块禁用标注（如 `.trend`、`hasAnyEnabledLabelMode == false`）时，**不篡改 `$0.labelMode` 的规范值**（防止用户在水平线设好标注 `.right` 后，在趋势线下切一下线型就把水平线规范标注抹成 `.hidden`）；
     - 面板③（原 `:142` 标注组灰态）：`DrawingStyleAvailability.uiLabelModeEnabled(mode, lineSubType: style.lineSubType, toolType: toolType)`（⚠️ 注意 `DrawingStyleParams.style` 是投影后的 `DrawingDefaultStyle`，对 `.trend` 此处四项 `.hidden / .show / .left / .right` 全部返回 `false`、整块置灰）。

---

### D149　跨工具默认样式不变量：中立解码 + 消费/显示投影（收口 Q17 + Q18）

1. **Q17 — 工具中立解码（`Models/DrawingEnums.swift` + `KlineTrainerPersistence/Internal/DrawingDefaultStyleColumn.swift`）**：
   - 在 `DrawingDefaultStyle` 扩展增加无参工具中立夹取 `public func sanitized() -> DrawingDefaultStyle`：
     仅把 `thickness` clamp 到 `Self.thicknessRange`，**绝不按任何工具规则改写 `lineSubType` 与 `labelMode`**；既有 `sanitized(for toolType:)` 复用 `self.sanitized()` 消除重复 clamp。
   - `DrawingDefaultStyleColumn.decode`（`:31` 与 `:44`）两处 `sanitized(for: .horizontal)` 全部改为 `sanitized()`（兼容既有 `g5c` 守卫）。
   - 效果：合法的 `.trend` 默认值 `.segment`（或带有 `.right` 标注的规范默认）无论通过 `pending_training` 还是 `pending_replay` 落盘再读回，均逐字段无损存活。
2. **Q18 — 消费点投影，不改写规范值**：
   - **落线消费点（`DrawingSession.commitPending(panelPosition:)`，`:314`）**：
     改为 `let s = defaultStyle.sanitized(for: tool)` 后再传入 `base.withStyle(s)`。
     `self.defaultStyle` 本身**一行不改**（存储的 `.segment` 规范值在用户切到水平线落第 1 条线时投影为 `.straight` 成功落库；再切回趋势线时仍以 `.segment` 落线）。
   - **面板回显消费点（`DrawingEditRouter.panelStyle(engine:)`，`:184-194`）**：
     当显示本局默认样式时（`.draw` 态，或 `.select` + 无选中），返回 `engine.drawingSession.defaultStyle.sanitized(for: panelToolType(engine: engine))`；`session.defaultStyle` 本身不改写。
     （例如 `defaultStyle.lineSubType == .segment` 时，在 `.horizontal` 工具下面板显示投影后的 `.straight`，`.segment` 按钮照常灰；切回 `.trend` 面板立即重新高亮 `.segment`。）
   - **撤销 / 重做原样回滚（`TrainingEngine.applyUndoEntry`，`:1696-1698`）**：
     保持现状原样恢复 `dd.before` / `dd.after`，**严禁**做兼容性改写；恢复后若与当前激活工具组合不合法，由上述两条投影点自然兜底，完美同时满足第 1 片 §8-Q18 的 **R-A（可用性）** 与 **R-B（保真性）**。

---

### D150　价格标签保持水平线专属（收口 Q10）

依据母 spec §3.1 与 §5.2（「趋势线：无标注」），趋势线**不渲染任何文字标签**。
- `Drawing/DrawingLabelLayout.swift:66` 的 `guard drawing.toolType == .horizontal else { return nil }` 与 `Render/KLineView+Drawing.swift:33` 保持原样不改；
- 新增负向测试锁定：即使给一条 `.trend` 画线人造赋予 `.left` / `.right` / `.show` 的 `labelMode`，`DrawingLabelLayout.labelContent(for:lineVisible:)` 仍恒返回 `nil`，证明 `.horizontal` 检查在这里是明确的领域边界而非遗漏。

---

### D151　多工具类型行 `DrawingTypeOverlay` 与工具切换交互（D22 / D31 / D38）

1. **阶段门控工具清单（D22）**：
   - 类型行只显示当前已实现工具 `[.horizontal, .trend]`（对应类型行第 1、第 2 个图标），其余 9 个未实现工具按 D22 继续不暴露。
2. **状态驱动接口（遵守 `DrawingInteractionUISourceGuardTests` 纪律）**：
   - `DrawingTypeOverlay` 接收：
     - `activeTool: DrawingToolType?`
     - `isDrawMode: Bool`
     - `onSelectTool: (DrawingToolType) -> Void`
     - `onTogglePosition: () -> Void`
   - 按钮状态语义：对工具 `t`，点亮条件为 `let isLit = isDrawMode && activeTool == t`；选中点亮呈浅蓝框（`Color.accentColor`），未点亮/选择态呈灰框（`Color.secondary.opacity(0.35)`）。
   - 趋势线图标：使用 SF Symbol `Image(systemName: "line.diagonal")`，无障碍标签 `.accessibilityLabel("趋势线")`（水平线保持 `.accessibilityLabel("水平线")`）；两个图标的无障碍状态值均区分会话态与激活态：`.accessibilityValue(isDrawMode ? (isLit ? "画线态（当前工具）" : "画线态（未激活）") : "选择态")`（避免画线态下未点亮图标误报为「选择态」）。
   - ⛔ 本视图内部仍**不得出现** `activeDrawingTool` 标识符或直接读取 `DrawingSession`，状态完全由外部参数注入。
3. **Host 可测点击分发单点（`DrawingEditRouter.selectOrToggleTool(_ tool: DrawingToolType, engine: TrainingEngine)`）**：
   - 从 `TrainingView` 的旧闭包下沉至 `DrawingEditRouter`（无 UIKit、host 全单测覆盖）：
     ```swift
     static func selectOrToggleTool(_ tool: DrawingToolType, engine: TrainingEngine) {
         guard DrawingToolType.implemented.contains(tool) else { return }
         let session = engine.drawingSession
         if session.mode == .draw && session.activeDrawingTool == tool {
             session.setMode(.select)
         } else {
             session.activate(tool: tool)
         }
     }
     ```
   - 交互语义自洽：
     - 点**当前已点亮**的图标 → 进入 `.select` 选择态（丢弃未完成 pending、清选中、保留 `activeDrawingTool`）；
     - 点**当前未点亮**的另一个已实现工具图标（无论当前是在 `.draw` 还是 `.select`）→ 调用 `session.activate(tool:)` 切换工具、丢弃旧工具未完成 pending、清空选中、回到 `.draw` 准备连续画新工具；
     - 切工具过程中 **`drawingModeActive` 保持 `true`，因此不清空深度 1 撤销栈（严守 D103 / `DrawingUndoStackTests`）**。
   - **拖动保护检查**：在 `.select` 态中若手势拖动进行中（`nodeDragInFlight`）按类型行选工具，`TrainingView` 可见下 `DrawingStylePanel` 内按 `styleEnabled` 是否该挡 `DrawingTypeOverlay`？不挡或挡？按 D135c：「`.select` 切换工具 / `activate` 属生命周期清理」—— `DrawingTypeOverlay` 本身不被 `DrawingStyleParams` 的 `.disabled(!styleEnabled)` 禁用（否则锁定一条线时将无法切回画线态画下一条线！）；若用户在真机拖黑点中途用另一只手强点切换工具，`DrawingSession.activate(tool:)` 内部 `clearSelection()` 自动调 `endNodeDrag()` 丢弃未提交拖动并安全切换。

---

### D152　节点登记表、Q21 与 Q24 终局闭合

1. **`DrawingNodeGeometry.toolsWithNodes`**（`Drawing/DrawingNodeGeometry.swift:25`）扩为 `[.horizontal, .trend]`。
2. **Q21（趋势线节点投影 + 近邻两节点歧义）**：
   - 补趋势线 2 锚 `DrawingNodeGeometry.marks` 测试：两锚点屏幕坐标逐个等于 `indexToX` / `priceToY`（且 `marks.count == 2`）。
   - 补趋势线真实 2 锚靠近时的 `hitTestNode` 测试：容差内两个真实节点靠得很近（均 ≤ 11pt）时，确定性命中较近者（距离严格相等取原下标较小者）。
3. **Q24（混合在屏/出屏锚点返回原 `anchors` 下标 — P1c 首次可构造）**：
   - 构造一条 `anchors = [offscreenA0, onscreenA1]` 的 `.trend`（`a0` 在视口左外、`a1` 在视口内，线穿过主图故 `isVisible == true`）：
     `marks` 返回 `[.proxy(index: 0, ...), .real(index: 1, ...)]`，点击 `a1` 处 `hitTestNode` **必须返回原下标 `1`**（而非筛选后 `.real` 数组的位置 `0`）。
   - 配端到端拖动（经 `DrawingNodeDrag` + `updateDrawingAnchor`）证明拖动在屏节点 `1` 只改写 `drawing.anchors[1]`，出屏锚点 `drawing.anchors[0]` 逐字段原样不变（终结 Q24「拖 A 实改 B」的静默危险）。
4. **Q23 自查**：趋势线选中节点沿用 `DrawingNodeRenderer`，日黑夜白实心圆，无描边、无蓝外圈（遵循 D107）。

---

### D153　契约与迁移状态

- **`CONTRACT_VERSION` 维持 `"1.15"`，不变。**
- **`PRAGMA user_version` 维持 `8`，无任何 DB 迁移，`m01-schema-versioning-contract.md` 矩阵与 bump 记录不动。**
- **逐条依据**（沿第 1 片 D114 + 拆分补充 §11.1 + 第 3 片 D144）：
  1. `.trend` 自 `1.11` 起已声明在 `DrawingToolType` 枚举中（`Models.swift:39`），不扩展值域；
  2. 不新增任何 `DrawingObject` / `DrawingAnchor` / `DrawingDefaultStyle` 存储字段或 DDL 列；
  3. 不改写已有持久化 key 的语义；`DrawingDefaultStyleColumn.decode` 仅放宽「不在解码边界按水平线强改已有 `.segment` 等非法横线默认」，对水平线落线语义经 D149 投影后完全等价。

---

## 2. 本 spec 核实过的事实（`origin/main` @ `bcbe6a1b`，逐条 `文件:行`）

| # | 事实 | 出处（`ios/Contracts/` 起） |
|---|---|---|
| F1 | `DrawingToolType.implemented = [.horizontal]`；`.trend` 已在目标 11 工具声明中 | `Sources/.../Models/Models.swift:39, 50` |
| F2 | `CONTRACT_VERSION = "1.15"`；`DrawingObject.==` 比较除 `id` 外的 17 个内容字段 | `Sources/.../Models/Models.swift:7, 366-375` |
| F3 | `DefaultDrawingInputController.minAnchors` 仍对非 `.horizontal` 返 `Int.max`；`shouldCommit` 仅读它 | `Sources/.../Drawing/DefaultDrawingInputController.swift:42-52` |
| F4 | `ChartContainerView.Coordinator.handleDrawingTap` `.draw` 分支已含多锚结构：`shouldCommit` 为 `false` 直接 `return`（未调用 `rebuildRenderState`） | `Sources/.../Render/ChartContainerView.swift:361-380` |
| F5 | `DrawingSession.commitPending` 已在 `:309-313` 拥有全锚同周期守卫 + 仅丢 pending 的处理，`:314` 读 `defaultStyle` | `Sources/.../Drawing/DrawingSession.swift:303-326` |
| F6 | `DrawingDefaultStyleColumn.decode` 两处写死 `.sanitized(for: .horizontal)` | `Sources/KlineTrainerPersistence/Internal/DrawingDefaultStyleColumn.swift:31, 44` |
| F7 | `DrawingEditRouter` 三处写死 `HorizontalLineTool.visibleGeometry`；`panelStyle` 直返 `defaultStyle` | `Sources/.../Drawing/DrawingEditRouter.swift:50, 184-194, 249, 382` |
| F8 | `DrawingStyleParams` 三处写死横线规则（线型灰态 / 二参归一化 / 标注灰态），无 `toolType` 参数 | `Sources/.../UI/DrawingStyleParams.swift:12-49, 142` |
| F9 | `DrawingStyleAvailability.styleRules` 仅 `[.horizontal: ...]`；`toolsWithStyleMatrix` 派生自 `Set(styleRules.keys)` | `Sources/.../Drawing/DrawingStyleAvailability.swift:23-58` |
| F10 | `DrawingNodeGeometry.toolsWithNodes` 仅 `[.horizontal]` | `Sources/.../Drawing/DrawingNodeGeometry.swift:25` |
| F11 | `KLineView.drawingTools` 为 `static let`，仅含 `.horizontal`；`draw` 在 `drawSelectionNodes` 之后仅画十字光标 | `Sources/.../Render/KLineView.swift:67, 149-155` |
| F12 | `DrawingLabelLayout.labelContent` 首行 `guard drawing.toolType == .horizontal` | `Sources/.../Drawing/DrawingLabelLayout.swift:66` |
| F13 | `TrainingEngine.updateDrawingStyle` / `updateDrawingAnchor` 检查 `isEditableToolType`（`:1200`, `:1288`）；`appendDrawing` / `appendReviewDrawing` 检查 `isRenderableSubType`（`:1164`, `:1324`）；`applyUndoEntry` 原样恢复 `defaultDelta`（`:1696-1698`） | `Sources/.../TrainingEngine/TrainingEngine.swift:1164, 1200, 1288, 1324, 1696-1698` |
| F14 | `TrainingEngineDrawingSessionTests` 与 `DrawingSessionSourceGuardTests` 含针对 `HorizontalLineTool.visibleGeometry(` 的源码守卫；`DrawingInteractionUISourceGuardTests` 含针对 `setMode(` / `isDrawMode` 的守卫；`DrawingTapHitShieldTests` 有 4 个调用 `ChartPanelsContainer(` 的测试壳 | `Tests/.../TrainingEngineDrawingSessionTests.swift:959, 962, 1009`、`Tests/.../Drawing/DrawingSessionSourceGuardTests.swift:73`、`Tests/.../Render/DrawingInteractionUISourceGuardTests.swift:34-99`、`Tests/.../Render/DrawingTapHitShieldTests.swift:341-435` |
| F15 | `DrawingStylePanelSourceGuardTests` 的 G5b 钉死 `HorizontalLineTool` 复用 `thicknessRange`，`:87` 断言 `"horizontalLabelModeEnabled"`，`:262` 锚定 `DrawingStyleParams(style: style, enabled: styleEnabled,`，`:333` 锚定 `DrawingTypeOverlay(isDrawMode: session.mode == .draw,` | `Tests/.../Render/DrawingStylePanelSourceGuardTests.swift:87, 262, 333, 374-386` |

---

## 3. 本片范围边界（做 / 不做）

### 3.1 做
1. `DrawingToolRegistry` 跨平台注册表 + `KLineView.drawingTools` 复用；
2. 消灭 `DefaultDrawingInputController.minAnchors`（Q12）；
3. `TrendLineTool`（2 锚 `.straight` / `.ray` / `.segment` + Liang-Barsky 裁剪 + 退化点防御 + 命中测试）；
4. D106 画制中间态渲染（`KLineRenderState.pendingAnchors` + `RenderStateBuilder.visiblePendingAnchors` + `DrawingPendingGeometry` + `KLineView+Drawing` + Coordinator 订阅与第 1 锚即时刷新）；
5. `DrawingEditRouter` 三处几何判据替换为工具注册表分发（Q16）；
6. `DrawingStyleAvailability` 新增 `uiLineSubTypeEnabled` 维度与 `.trend` 行 + `DrawingStyleParams` 三处 tool-aware 化与 `hasAnyEnabledLabelMode` 保护（Q8 / Q14 / Q15）；
7. `DrawingDefaultStyleColumn` 工具中立解码 + `DrawingSession.commitPending` / `DrawingEditRouter.panelStyle` 消费与回显投影（Q17 / Q18）；
8. `DrawingTypeOverlay` 双图标（水平线 + 趋势线）及 `DrawingEditRouter.selectOrToggleTool`（D22 / D151）；
9. `DrawingNodeGeometry.toolsWithNodes` 加入 `.trend`（Q21 / Q24）；
10. 新增与翻新测试、源码守卫、变异验证、三绿门、Catalyst 基线同步与中文验收清单。

### 3.2 不做
- **通道线（`channel`）、箱体（`rect`）、折线（`polyline`）与画制中临时 4 键**（分属第 5 / 第 6 片）；
- **箱体与折线的 Q14 测试桩**（第 1 片已明定各自与对应工具同片落地）；
- **P2（比例/测量类 5 工具）、P3（文字标注）、P4（放大镜 + 吸附）、P5（复盘集成）、P6（主页全局画线设置）**；
- **`DrawingModeBar` 底栏键数或动作改动**；
- **`CONTRACT_VERSION` bump / DB 迁移 / m01 矩阵改动**（D153）；
- **新增拖节点手势语义**（第 3 片已完整建立通用节点拖动机制，本片只补「拖趋势线第 1 / 第 2 锚点」端到端验证）。

---

## 4. 既有测试与源码守卫同步清单（D154）

以下既有测试因显式钉死「本仓仅实现了水平线」或「仅水平线调用签名」，本片落地趋势线时必须**逐条明确更新其期望值**，禁止静默绕过或删除守卫内核：

| # | 文件与位置（`Tests/KlineTrainerContractsTests/` 起） | 现断言内容 | 本片翻新后的断言 |
|---|---|---|---|
| 1 | `Drawing/DrawingToolTypeCaseIterableTests.swift:29` | `DrawingToolType.implemented == [.horizontal]` | 更新为 `[.horizontal, .trend]` |
| 2 | `Drawing/DrawingUndoStackTests.swift:218-225` | `:223` 断言 `DrawingToolType.implemented == [.horizontal]`；`:220-222` 注释点名 `.trend` 且误称 `DrawingToolType` 非 `CaseIterable` | 早退测试的未实现工具改用 `.channel`，前提同步为 `!DrawingToolType.implemented.contains(.channel)`，同步更新 `:220-222` 注释（去掉 `.trend` 与非 `CaseIterable` 误述）并保持两处早退语义不变 |
| 3 | `Drawing/DrawingToolStyleMatrixTests.swift:29, 42-102` | `toolsWithStyleMatrix == [.horizontal]`；其余 12 个工具（含 `.trend`）全归入「表外」 | `toolsWithStyleMatrix == [.horizontal, .trend]`；非表内工具为剩余 11 个（验证「表外数量 == 11」防空转）；单独对 `.trend` 逐格断言：`renderableLineSubType` 全 `true`、`uiLineSubTypeEnabled` 全 `true`、`normalizedLabelMode` 12 格全回落 `.hidden`、`isEditableToolType(.trend) == true` |
| 4 | `Drawing/DrawingToolStyleMatrixGuardTests.swift:28, 80-98` | `T2`：`styleRules[` 恰好 2 处；`T1f`：`func minAnchors(` 恰好在 `DefaultDrawingInputController` | `T2`：因 `uiLineSubTypeEnabled` / `uiLabelModeEnabled` / `hasAnyEnabledLabelMode` 也查 `styleRules[`，更新为确切查表计数 **5**（且全部在 `DrawingStyleAvailability.swift`）；`T1f`：翻转为 **Q12 单一真相守卫**：源码中 `minAnchors(` 出现 **0** 处，`DefaultDrawingInputController.swift` 必调 `DrawingToolRegistry.tools[` 且仍不含 `styleRules` |
| 5 | `Drawing/DrawingObjectStyleEditTests.swift:56-135` | 把 `.trend` 当作「未实现工具」证明 `isEditableToolType(.trend) == false`，以及在 `withStylePreservesNonHorizontalLabelMode` / `labelModeNormalizationIsToolAware` 中用 `.trend` 测未注册工具 | 改用未实现工具 `.channel` / `.rect` 等测未实现拒编辑与未注册归一化；同时证明 `.horizontal` 与 `.trend` 均为 `isEditableToolType == true`、`normalizedLabelMode(.trend, ...)` 归 `.hidden` 且 `implemented == toolsWithStyleMatrix` 依然相等 |
| 6 | `Drawing/DrawingNodeGeometryTests.swift:30, 127-135` | `:30` 断言 `toolsWithNodes == [.horizontal]`；`:127-135`（`unregisteredToolHasNoNodes`）以 `.trend` 为未登记工具 | `:30` 更新为 `[.horizontal, .trend]`；`:127-135` 未登记工具改用 `.channel`，`.trend` 真实/代理节点由 Q21-1 / Q24-1 覆盖 |
| 7 | `Render/DrawingStylePanelSourceGuardTests.swift:87, 262, 333` | `:87` 查 `horizontalLabelModeEnabled`；`:262` 锚 `DrawingStyleParams(style: style, enabled: styleEnabled,`；`:333` 锚 `DrawingTypeOverlay(isDrawMode: session.mode == .draw,` | `:87` 改为查 `uiLabelModeEnabled` 且禁止面板直接调 `horizontalLineSubTypeEnabled(` / `horizontalLabelModeEnabled(` / `isRenderableSubType(`；`:262` 同步 `toolType:` 传参；`:333` 同步 `activeTool: session.activeDrawingTool, isDrawMode: session.mode == .draw,`（恰好 2 处） |
| 8 | `Render/KLineViewCompileTests.swift:39-45` | `L8c 契约: 生产渲染注册表里确实没有 .trend` | 翻转为断言 `.horizontal` 与 `.trend` **均已注册**在 `DrawingToolRegistry.tools` / `KLineView.drawingTools` 中，而未实现的 `.channel` 仍为 `nil`（保持 L8c 语义对未实现工具仍成立） |
| 9 | `Drawing/DrawingSessionSourceGuardTests.swift:73` | `commitPending` 到 `routeDrawingCommit` 之间断言 `"HorizontalLineTool.visibleGeometry("` | 更新为断言 `"isDrawingVisible("`（且 `DrawingEditRouter` 全局调用 `"HorizontalLineTool.visibleGeometry("` 为 **0** 次） |
| 10 | `TrainingEngineDrawingSessionTests.swift:959, 962, 1009` | `DrawingEditRouter.swift` 中先于引擎调用出现 `"HorizontalLineTool.visibleGeometry("` | 更新为检查 `"isDrawingVisible("`（仍要求出现在 `engine.updateDrawingStyle(` 与 `engine.setDrawingLocked(` 之前） |
| 11 | `Render/DrawingInteractionUISourceGuardTests.swift:34-55, 90-99, 205-224` | `:36-44` 检查 `setMode(` 在 `TrainingView.swift`；`:48-55, 90-99` 检查 `DrawingTypeOverlay` 内 `isDrawMode` 绑定；`:205-224`（`panelRoutesByMode`）以 `onToggleMode:` 为闭包终点锚 | `:36-44` 更新为：`setMode(` 与 `.activate(tool:` 均唯一收敛于 `DrawingEditRouter.selectOrToggleTool`，`TrainingView.swift` 零直调；`:48-99` 检查 `DrawingTypeOverlay` 按 `[.horizontal, .trend]` 各自绑定 `isLit`（禁止 `activeDrawingTool`）；`:205-224` 将终点锚从 `onToggleMode:` 更新为 `onSelectTool:` |
| 12 | `Render/ChartContainerViewDrawingSessionTests.swift:81-113` | `:81-96` 与 `:104-113` 两处均用 `.trend` 作为未实现工具测「跨面板或未达锚数不提交」 | 两处未实现工具 premise 均改用 `.channel` 保持原测试语义；另有专门多锚 `.trend` N1 / N2 / N6 测试 |
| 13 | `Render/DrawingTapHitShieldTests.swift:341-435, 180` | `:341-435` 四个测试壳调用旧签名 `ChartPanelsContainer`；`:180` 仅查水平线标签 | 更新 `ChartPanelsContainer` 新参数传入 `toolType` / `onSelectTool`；`:182` 追加 `.accessibilityLabel("趋势线")` 检查 |
| 14 | `KlineTrainerPersistenceTests/PendingDefaultStyleColumnTests.swift:168-174` | `segment_on_disk_is_sanitized_on_read` 断言磁盘上的 `.segment` 读回后被改成 `.straight` | **Q17 语义反转**：断言两张表读回后均保留 `lineSubType == .segment` 且同时保留 `.right` 标注、仅 `thickness` 被 clamp 到 `1...5` |
| 15 | `Render/DrawingLayoutInvariantTests.swift:79-88` | 使用旧签名调用 `ChartPanelsContainer`（含 `onToggleMode:`） | 同步更新为 `ChartPanelsContainer` 新签名（传 `toolType` / `onSelectTool`） |
| 16 | `Drawing/DrawingDefaultStyleSanitizeTests.swift:40-53` | `T15b` 的 `non_horizontal_tool_keeps_its_label` / `non_horizontal_tool_keeps_its_subtype` 用 `.trend` 作为未注册工具保留原值 | 将未注册工具测试改用 `.channel`，同时补充验证 `.trend` 保留 `.segment` 并把 `.left` 归一化为 `.hidden` |
| 17 | `TrainingEngineDrawingSessionTests.swift:362-392, 1147-1160` | `beginDrawingSessionRejectsUnimplementedTool`、`activateDrawingToolRejectsUnimplementedTool` 与 `unimplementedToolLineIsDeletable` 用 `.trend` 作为未实现工具（fail-closed 拒进会话 / 不可改样式但可删） | 三处未实现工具测试均改用 `.channel` 保持原 fail-closed 契约，`.trend` 入口与可编辑语义由本片专项测试覆盖 |
| 18 | `Drawing/DrawingEditDurabilityGateTests.swift:124-138, 267-298` | `unimplementedToolLineIsPreservedNotEditable` 与 `L8 futureToolTypeIsNotHittable` 以 `.trend` 测「未实现工具不可编辑 / 注册表缺失不命中」 | 两处未实现工具测试均改用 `.channel`（`L8` 证明 `.channel` 在 `DrawingToolRegistry.tools` 下不命中，对照 `.horizontal` / `.trend` 命中）；`L8b :304-325` 保留不动 |
| 19 | `Drawing/DrawingEditRouterTests.swift:341-357` | 以 `.trend` 作为未实现工具且前提断言 `isEditableToolType(.trend) == false` | 改用未实现工具 `.channel` 保持同语义与前提断言 |
| 20 | `Drawing/NodeDragPreconditionsTests.swift:111-127` | 以 `.trend` 作为未实现工具且前提断言 `isEditableToolType(.trend) == false` | 改用未实现工具 `.channel` 保持同语义与前提断言 |
| 21 | `Drawing/UpdateDrawingAnchorTests.swift:177-192` | `unsupportedToolTypeRejectsAnchorEdit` 以 `.trend` 测 `updateDrawingAnchor` 拒绝未实现工具 | 改用未实现工具 `.channel` 保持拒编辑契约；`.trend` 锚点编辑由 Q24-1 / T-Drag 覆盖 |

> **同步更新的承载性注释（避免代码行为与注释矛盾）**：
> `DrawingStyleAvailability.swift:1-3, 43, 52, 84-86`（补齐 `.trend`，未注册示例改 `.channel`）、`DrawingObjectStyleEdit.swift:35-36`（未注册示例改 `.channel`，说明 `.trend` 按矩阵归 `.hidden`）、`DrawingDefaultStyleColumn.swift:39-43`（移除过时的「P1c 必须回来重判 `.horizontal`」警告，改为工具中立解码 + 使用点投影说明）、`DrawingSession.swift:308`（多锚 `.trend` 下混周期拒绝真实可达）、`KLineView.swift:63-66`（说明只读转发 `DrawingToolRegistry.tools`）、`DrawingTypeOverlay.swift:1-8, 26`（说明显示已实现双工具 `[.horizontal, .trend]`）。

---

## 5. 必须存在的测试与守卫（D155）

> **纪律**：每条断言必须明确写出「反假绿自检」——若被测行为根本没发生，该断言是否一定失败。

### 5.1 上游 P1c-4 点名测试（N1–N10）

| # | 测试名与核心断言 | 层 | 反假绿自检（缺一不可） |
|---|---|---|---|
| **N1** | **点一下不成线**：`.trend` 落第 1 锚 → `drawings` 长度不变、`pendingAnchors.count == 1`、`selectedDrawingID == nil`、`DrawingPendingGeometry` 产出 **1 个 `.real`、0 条线段** | host + Catalyst | 必须同时断言 `drawings.count` 不变、选中仍为 `nil` 且 `segments.isEmpty` |
| **N2** | **点第 2 下才成线并自动选中**：同周期主图落第 2 锚 → `drawings` +1（`toolType == .trend`, `anchors.count == 2`）、`pendingAnchors.isEmpty`、`selectedDrawingID == 新线.id`、`renderState.selectedDrawingID == 新线.id` | host + Catalyst | 对照 `N1`：第 1 锚未提交、第 2 锚提交，防止单锚提交或未接自动选中 |
| **N3** | **无橡皮筋预览（D106）**：落第 1 锚后无论平移或缩放到何种视口，`DrawingPendingGeometry.elements` 返回 `segments.count == 0`、`marks.count == 1` | host | **断言具体计数 `marks.count == 1` 与 `segments.count == 0`**，禁止写「没画虚线」这种空洞否定式 |
| **N4** | **同周期不变量（切周期丢 pending）**：用 **`TrainingEngineInteractionTests.engineMultiPeriod()` + `.toSmaller`**（严禁 `preview()`），`.trend` 落第 1 锚 → 竖滑切周期 → `pendingAnchors.isEmpty`、`drawings` 无混周期线、且 `drawingModeActive == true` & `activeDrawingTool == .trend` | host | 验证切周期前 `pendingAnchors.count == 1` 且确实切到了新周期（防 `engine.switchPeriodCombo` no-op 恒绿） |
| **N4b** | **人造混周期输入被拒交（工具无关，一次锁死）**：绕过 UI 直接向 `DrawingSession.commitPending` 喂 `[m3Anchor, m60Anchor]` → 返回 `nil`、`pendingAnchors.isEmpty`、**工具 `.trend` 与 `drawingModeActive == true` 原样存活** | host | 对照同周期 `[m3Anchor, m3Anchor2]` 同一入口返回非 `nil` |
| **N5** | **换工具丢 pending**：`.trend` 落第 1 锚 → `selectOrToggleTool(.horizontal, engine:)` → `pendingAnchors.isEmpty`、`activeDrawingTool == .horizontal`、`mode == .draw`、`drawingModeActive == true` | host | 必须断言原先的 `.trend` 锚已清零，否则水平线落 1 锚时将混入旧锚 |
| **N6** | **跨面板落锚丢旧 pending**：上面板落第 1 锚 → 下面板落第 2 锚 → 上面板旧 pending 被丢弃、`pendingAnchors.count == 1` 且 `pendingAnchorPanel == .lower`、`drawings` 无新增 | host | 必须在 `pendingAnchors` 里检查 `period` 与 `candleIndex` 确实等于下面板刚点下去的那一锚 |
| **N7** | **三种线型子类几何与命中区分**：`.segment` / `.ray` / `.straight` 三档各自校验裁剪终点坐标与垂距命中；**p1→p2 延长线超过 p2 的点**在 `.ray` 与 `.straight` 命中、在 `.segment` **不命中**；**p1 反向延长线上的点**在 `.straight` 命中、在 `.ray` 与 `.segment` **均不命中** | host | 必须包含这 2 个跨子类区分点；另有垂直两锚（同 K 线不同价位）、反向射线（p2 在 p1 左侧）、超框完全脱靶、以及两锚屏幕坐标重合 → `visibleSegment == nil` |
| **N8** | **趋势线样式真的能改（两处都加）**：经 `applyPanelStyleMutation` 修改趋势线的颜色、粗细、线样式、线型（`.straight` → `.ray` → `.segment`），持久化字段 `drawings` 均真实改变；同时证明 `implemented == toolsWithStyleMatrix` | host | 修改后直接读取 `engine.drawings[0]` 具体字段比对新值，且在 `.segment` 下选中线照常可见可改 |
| **N9** | **残留②正式解除（配对第 1A 片 N9）**：一条 `locked == true` 的 `.trend`（分别测试 `.segment` 与 `.ray`）在图表内单击命中并选中 → `lockButtonEnabled == true` → `toggleLockSelected` 解锁 → `deleteSelected` 成功删除 | host | 先验证锁定态下 `deleteSelected == false`、`toggleLockSelected` 后 `locked == false` 再删除 |
| **N10** | **第 3 组第 ① 项（三条持久化路径往返）**：一条 2 锚 `.trend`（`.segment`）分别经 `finalize`（`drawings` 关系表） / `pending`（`pending_training` & `pending_replay` JSON blob） / `review`（`appendReviewDrawing` + `review_archive`）存 → 读，深度逐一断言 `anchors.count == 2` 及每锚的 `period / candleIndex / price` | persistence | 必须跑满 3 条独立持久化路径与 `pending_replay` |

### 5.2 Q14 / Q16 / Q17 / Q18 / Q21 / Q24 / D146 / D151 专项测试

| # | 测试名与核心断言 | 层 | 反假绿自检 |
|---|---|---|---|
| **Q14-1** | **两维分叉实证（趋势线）**：`.trend` 下 `uiLineSubTypeEnabled` 三档全 `true`、`uiLabelModeEnabled` 四档全 `false`、`hasAnyEnabledLabelMode(.trend) == false`、`normalizedLabelMode` 12 格全落 `.hidden`，同时 `renderableLineSubType` 全 `true` | host | 对照 `.horizontal`：`.segment` 在 `uiLineSubTypeEnabled == false` 而 `.left/.right/.hidden` 在 `uiLabelModeEnabled == true` |
| **Q16-1** | **`.trend` + `.segment` 5 步端到端**：经 `DrawingEditRouter.commitPendingAndSelect` 落库 → 选中 → `applyStyle` 改样式 → `toggleLockSelected` 加锁/解锁 → `deleteSelected` 删除 | host | 5 项动作缺一不可，且用 `HorizontalLineTool.visibleGeometry` 会直接返回 `nil` 的 `.segment` 构造，证明走通的是 `TrendLineTool.isVisible` |
| **Q17-1** | **`pending_training` 与 `pending_replay` 工具中立解码往返**：存一份 `lineSubType == .segment, labelMode == .right, thickness == 99` 的 `DrawingDefaultStyle`，经两个 repo 真写库再真读回 → `.segment` 与 `.right` 原样保真、`thickness` clamp 为 `5` | persistence | 两条 repo 各自测一遍（G7），并验证传入 `.segment` 不会被改成 `.straight` |
| **Q18-1..8** | **Q18 全套 8 档**（第 1 片 §8-Q18 逐条）：① `.trend` 设 `.segment` → 切 `.horizontal` → 第 1 下点击直接落出 `.straight`；② resume `.segment` 默认 → 进画线（`.horizontal`）第 1 下落线成功；③ ④ 趋势线 `.segment` 改水平线后 ↩ / ↪ 仍第 1 下落线成功；⑤ 反向对照：在 `.trend` 自己下落线出 `.segment`；⑥ 切水平线后切回 `.trend` → `defaultStyle.lineSubType == .segment` 且 `panelStyle == .segment`；⑦ resume `.segment` 默认 → 进画线（激活 `.horizontal`）→ 真存盘（`savePending`）+ **重新加载** → 读回仍是 `.segment`；⑧ ↩ / ↪ 后检查 `defaultStyle` 规范值逐字段未变 | host + persistence | ⑦ 必须真落盘再解码（防仅内存通过）；外加第 ⑨ 档：`defaultStyle.labelMode == .right` → 切到 `.trend` → 通过面板语义切换线型为 `.segment` → 切回 `.horizontal` 时 `labelMode` **仍是 `.right`**（证明 `hasAnyEnabledLabelMode` 未篡改标注规范值） |
| **Q10-1** | **标签边界正负对照**：`.trend` 配 `.right`/`.left`/`.show` 均返回 `DrawingLabelLayout.labelContent == nil`；同函数对 `.horizontal` + `.right` 返回非 `nil` | host | 防函数恒返 `nil` 的反向对照不可少 |
| **Q21-1** | **趋势线节点投影 + 近邻两节点歧义**：2 锚 `.trend` → `marks.count == 2`、各真节点坐标逐字等于 `indexToX`/`priceToY`；两锚相距 4pt（均 ≤ 11pt）→ 点击偏近其中之一返较近者下标，等距返原下标较小者 `0` | host | 不等距时分别测靠近 `0` 与靠近 `1` 两点，防恒返 `0` |
| **Q24-1** | **1 锚出屏 + 1 锚在屏返回原下标 `1` 及端到端拖动**：`.trend` `anchors = [a0(左出屏), a1(屏内)]` → `marks` 为 `[.proxy(0), .real(1)]` → 点 `a1` 处 `hitTestNode == 1`；拖动节点 `1` 后 `drawings[0].anchors[1]` 更新且 `anchors[0]` 逐字段不变 | host | 若实现误用筛选后数组下标会返回 `0` 并误改 `a0`，本档当场红 |
| **T-Drag** | **拖动趋势线第 1 / 第 2 节点 + 拖到同另一锚重合 fail-closed**：完整 `.began → .changed → .ended` 拖节点 `0` 与节点 `1` 各自只入 1 条撤销记录；把节点 `0` 拖到与节点 `1` 同屏坐标时，`producesRealNode` 返 `false`、夹取/拒绝不产生零长度幽灵线 | host | 验证 `anchors[1]`（拖 `0` 时）与 `anchors[0]`（拖 `1` 时）各自保持原值，且 `visibleSegment != nil` |
| **T-UI** | **类型行交互 + `DrawingTypeOverlay` 渲染与开关**：`selectOrToggleTool` 覆盖「点亮工具→切 `.select` / 切另一工具→丢 pending 保画线态保撤销栈 / 未实现工具 no-op」；Catalyst 真测 `DrawingStyleParams` 传入 `.trend` 渲染、及类型行双图标可达 | host + Catalyst | 含撤销栈在切工具 `.horizontal ↔ .trend` 后仍可撤销的正面断言（D103） |

### 5.3 源码守卫（G1–G5）

| # | 守卫 | 反假绿自检 |
|---|---|---|
| **G1** | **Q12 单一真相**：全 `Sources/` 中 `minAnchors(` 出现 **0** 次；`DefaultDrawingInputController.swift` 出现 `DrawingToolRegistry.tools[` 且不出现 `styleRules` | 反向自检：命中已知锚点 `func shouldCommit(` |
| **G2** | **D120 有效性隔离**：沿 `DrawingToolStyleMatrixGuardTests.t2b` 验证 `isRenderableSubType(` 仅出现在原四文件，且 `UI/` 零命中；同时验证 `DrawingStyleParams.swift` 的灰态判据走 `uiLineSubTypeEnabled(` / `uiLabelModeEnabled(`（连同 D148 面板② 所需的 `hasAnyEnabledLabelMode(` 与三参 `normalizedLabelMode(current:lineSubType:toolType:)`，且绝不调用 `isRenderableSubType(`） | 反向自检：逐个断言三处写入闸各自命中 |
| **G3** | **Q16 路由去横线化**：`DrawingEditRouter.swift` 中 `HorizontalLineTool.visibleGeometry(` 出现 **0** 次，`isDrawingVisible(` 在 `:50` / `:249` / `:382` 对应路由各命中 1 次且调用 `DrawingToolRegistry.tools[` | 反向自检：确认 `isDrawingVisible(` 定义体与三个调用点均命中 |
| **G4** | **样式面板无横线专用泄漏**：`DrawingStyleParams.swift` 不出现 `horizontalLineSubTypeEnabled(`、`horizontalLabelModeEnabled(`，且两参 `normalizedLabelMode(` 在 `UI/` 中命中 **0** 次 | 反向自检：确认存在 `uiLineSubTypeEnabled(`、`uiLabelModeEnabled(`、`hasAnyEnabledLabelMode(` 与三参 `normalizedLabelMode(current:` |
| **G5** | **D106 订阅与四集等式**：`ChartContainerView.swift` 在 `guard bounds.width > 0` 之前读取 `pendingAnchors`、`pendingAnchorPanel`、`defaultStyle`、`activeDrawingTool` 与 `mode`；四集等式 `implemented == Set(DrawingToolRegistry.tools.keys) == toolsWithStyleMatrix == toolsWithNodes` 成立 | 反向自检：位置关系逐字段用索引 `<` 严格比较（同 `DrawingSessionSourceGuardTests:183`） |

### 5.4 变异验证矩阵（plan 实施阶段逐条实跑、登记红掉的精确测试名）

1. 把 `TrendLineTool.visibleSegment` 的 `.ray` 改成只向右延伸（`dx < 0` 时返回 `nil`）→ **N7 反向射线档红**；
2. 去掉 `TrendLineTool.visibleSegment` 的两点重合 `dx == 0 && dy == 0` 返回 `nil` → **D146 退化重合档红**；
3. 把 `TrendLineTool.hitTest` 改成用无裁剪直线而非裁剪段 → **N7 `.segment` 区分点红**；
4. `DefaultDrawingInputController.shouldCommit` 保留 `1` 而不读 `DrawingToolRegistry` → **N1 红**；
5. `DrawingPendingGeometry` 在 1 锚时追加一条假线段 → **N3（segments.count == 0）红**；
6. `DrawingEditRouter.applyStyle` 改回 `HorizontalLineTool.visibleGeometry` → **Q16 `.segment` `.trend` 改样式档红**；
7. `DrawingEditRouter.commitPendingAndSelect` 改回 `HorizontalLineTool.visibleGeometry` → **Q16 `.segment` `.trend` 落库档红**；
8. `DrawingEditRouter.selectionGeometryVisible` 改回 `HorizontalLineTool.visibleGeometry` → **Q16 `.segment` `.trend` 可用性档红**；
9. `DrawingStyleAvailability.styleRules[.trend]` 拿掉或 `uiLineSubTypeEnabled` 复用到有效性列（令箱体测试式全 false）→ **T2b / Q14-1 红**；
10. `DrawingStyleParams` 切线型时不检查 `hasAnyEnabledLabelMode` 无条件把 `labelMode` 归一 → **Q18 第 ⑨ 档红**；
11. `DrawingDefaultStyleColumn.decode` 保持 `.sanitized(for: .horizontal)` → **Q17-1 两 repo 往返红**；
12. `DrawingSession.commitPending` 用原 `defaultStyle` 不投影 → **Q18-1（切水平线第 1 下落线）红**；
13. `DrawingSession.commitPending` 投影时顺手写回 `self.defaultStyle`（退化为方案 i）→ **Q18-6 / Q18-7（R-B）红**；
14. `DrawingNodeGeometry.hitTestNode` 误返回 `.real` 过滤后数组的枚举下标 → **Q24-1（返回下标 `1`）红**；
15. `DrawingEditRouter.selectOrToggleTool` 切工具时误调用 `clearDrawingUndoStack` → **T-UI 撤销栈保留红**。

---

## 6. 中文非程序员验收清单骨架（D156）

> **已知设计限制（写入正式验收单开头，非 bug）**：
> - 类型行只显示当前已实现的 2 个工具（水平线、趋势线）；通道线、箱体、折线将在后续片出现；
> - 在趋势线下把线型选成「线段」后再切到水平线，由于水平线不支持线段，界面会自动按「直线」显示并画成直线；**再切回趋势线时，你先前选的「线段」设置还在**；
> - 几条线重合时，单击仍只能选中最上层（最后画的）那条。

| # | 动作 | 预期 | 通过/不通过 |
|---|---|---|---|
| 1 | 进画线模式，在类型行点「趋势线」图标（变为蓝框），在图上任意 K 线位置点第 1 下 | 屏幕上出现 **1 个黑色实心小圆点**（夜间为白色），没有任何线段 | ☐ 通过 ☐ 不通过 |
| 2 | 点完第 1 下后松开手指，晃动或轻微缩放/平移图表再看屏幕 | 仍然只有那 1 个黑点，**没有任何虚线或实线跟着手指跑** | ☐ 通过 ☐ 不通过 |
| 3 | 在图上另一根不同高度的 K 线上点第 2 下 | 两点之间**立刻**连成一条线，且这条线**已经是选中态**（两端各有一个黑点，底栏 🗑 和 🔒 变亮） | ☐ 通过 ☐ 不通过 |
| 4 | 在样式面板把线型改为「射线」，分别画一条**左→右**的趋势线和一条**右←左**的趋势线 | 射线都从第 1 个点出发、穿过第 2 个点一直延到图边界，第 1 个点另一侧**不延伸** | ☐ 通过 ☐ 不通过 |
| 5 | 把线型改为「线段」再画一条趋势线 | 只画两个黑点之间的那一段，两头都不延伸 | ☐ 通过 ☐ 不通过 |
| 6 | 把线型改为「直线」再画一条趋势线 | 过两个点向图表**两边边界**无限延伸 | ☐ 通过 ☐ 不通过 |
| 7 | 画完第 1 个点后，**直接在图上竖直甩动切换周期** | 那个未完成的黑点立刻消失，新周期里**不会**留下半条线，而且仍在画线模式、仍选着趋势线 | ☐ 通过 ☐ 不通过 |
| 8 | 画完第 1 个点后，点击类型行的「水平线」图标 | 那个未完成的黑点消失，图标亮框切到水平线；在图上点 1 下立刻画出一条水平线 | ☐ 通过 ☐ 不通过 |
| 9 | 选中一条已画好的趋势线，按住**第 1 个黑点**或**第 2 个黑点**任意方向拖动（包括把第 1 个点滑出屏幕左侧、只拖留在屏幕里的第 2 个点） | 只动被按住的那一端，另一端纹丝不动（就算另一端滑出屏幕了，也绝不会错拖） | ☐ 通过 ☐ 不通过 |
| 10 | 选中一条「线段」形态的趋势线，改变它的颜色、粗细、线样式，并点 🔒 锁定、解锁、最后点 🗑 删除，再点 ↩ 撤销 | 样式都能立刻改变、锁定后黑点拖不动、解锁可删除、点 ↩ 能完整找回 | ☐ 通过 ☐ 不通过 |
| 11 | 看趋势线下的样式面板「标注」那一行 | **「标注」整排（隐藏 / 显示 / 左 / 右）全部是灰的、点不动**（趋势线不显示文字标注） | ☐ 通过 ☐ 不通过 |
| 12 | 在趋势线下把线型设为「线段」→ 点水平线画一条横线 → 再点回趋势线 | 切到水平线时第 1 下就能正常画出「直线」（不会点了没反应）；切回趋势线时线型**仍是先前选的「线段」**，退出 App 重进续局同样还在 | ☐ 通过 ☐ 不通过 |
| 13 | 在趋势线模式下再次点击已经蓝框亮起的「趋势线」图标 | 两个工具图标都熄灭成灰框（进入选择态）；在图上点线选中、点空白处取消选中 | ☐ 通过 ☐ 不通过 |
| 14 | 尽量在同一根 K 线的几乎相同价位连点两下画趋势线 | 不会画出一条看不见的幽灵线，也不会卡死 | ☐ 通过 ☐ 不通过 |

---

## 7. 契约 / 闸门 / 基线同步与对第 5、6 片的交接

### 7.1 三绿门与 Catalyst 基线四处同步

1. **三绿门（作者亲核，clean build）**：
   - Host：`swift test`（注意既有 XCTest 汇总需单查 `Executed N tests, with 0 failures`，剥 ANSI 颜色码查编译器 `error:`）；
   - Catalyst：`xcodebuild test -scheme KlineTrainerContracts-Package -destination 'platform=macOS,variant=Mac Catalyst' -only-testing:KlineTrainerContractsTests`（独立 `mktemp -d` `-derivedDataPath`）；
   - `.github/scripts/catalyst-gate.sh` 与 `.github/scripts/catalyst-gate.test.sh`。
   - ⚠️ 新增 `@Observable` 存储属性时若遇到无关 SIGSEGV，必须先 `rm -rf ios/Contracts/.build`（本片 `DrawingSession` 无新增存储属性，若需重编仍按此纪律）。
2. **新增 UIKit-gated 用例时必须同步的四处制品**：
   - ① `.github/scripts/catalyst-uikit-baseline.txt`（必须用 `python3 .github/scripts/uikit-expected-tests.py` 重新生成，严禁手打）；
   - ② `.github/scripts/catalyst-total-baseline.txt`（实测增量超过 `±30` 时同步更新）；
   - ③ `.github/scripts/fixtures/pass-main-current.log`（从本轮真冷构建日志重裁）；
   - ④ `.github/scripts/catalyst-gate.test.sh` 中硬编码的回显总数与文档声明。
3. **正式验收单落点**：`docs/superpowers/acceptance/2026-11-27-drawing-tools-p1c-4-trendline.md`（由第 6 节骨架补齐真机执行结果字段）。
4. **交付节奏**：遵循 D110，独立分支 `drawing/p1c-4-trendline`，逐片经 spec 对抗审查 → plan 对抗审查 → TDD 实施 + 变异验证 → 三绿门 → whole-branch 对抗审查 → PR 合入 `main`；本片合入 `main` 之前第 5 片不开工。

### 7.2 明确交接给第 5 / 第 6 片的遗留事项（本片不动）

1. **Q14 的箱体 / 折线测试**：第 5 片实现 `RectTool` 时**必须**在 `styleRules` 中写 `renderableLineSubType: { _ in true }` + `uiLineSubTypeEnabled: { _ in false }`，并配齐「箱体落线成功 + 线型全灰」双半测试；第 6 片实现 `PolylineTool` 同理；
2. **Q6（通道线 / 箱体填充带层级与不透明度）**：归第 5 片；
3. **Q4 / Q5 / Q20（折线零锚回退、单锚完成、节点选中态禁复活 `selectionRGBA`）**：归第 6 片；
4. **第 5 / 第 6 片每工具扩展契约**：每新加一个工具，同步扩展 `DrawingToolRegistry.tools`、`DrawingToolType.implemented`、`DrawingStyleAvailability.styleRules`、`DrawingNodeGeometry.toolsWithNodes` 四处登记，并各自按 Q21 补节点投影与近邻命中测试、按 §8 补零迁移往返 / 同周期不变量 / 三路径持久化举证；
5. **已知人工认领项（不重提）**：第 1 片 Q11（归档死锁恢复出口，未排期）、第 2 片 Q22（1b 既有多条行为验收择期补验）。
