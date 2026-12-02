# 划线工具扩充 · P2a spec：黄金率 `GoldenRatioTool` + 波浪尺 `WaveRulerTool` + 两列对齐比例股价标注 + 样式投影泛化

- **上游母 spec**：[`docs/superpowers/specs/2026-07-04-drawing-tools-expansion-design.md`](./2026-07-04-drawing-tools-expansion-design.md)（§3.1 样式矩阵、§5.5 黄金率、§5.6 波浪尺、§6 节点模型、§15 P2、D3、D4）
- **可视化参考稿**：[`docs/superpowers/mockups/2026-07-03-drawing-tools-expansion.html`](../mockups/2026-07-03-drawing-tools-expansion.html)（黄金率 `:1640-1746`、波浪尺 `:1748-1872`、长按样式面板 `:893`/`:974`、图标 SVG `:214-215`、设计说明 `:2862-2863`）
- **直接前序 · P1c-6 折线 spec**：[`docs/superpowers/specs/2026-12-02-drawing-tools-P1c-6-polyline-design.md`](./2026-12-02-drawing-tools-P1c-6-polyline-design.md)（已随 PR #221 合入 `origin/main`）
- **本 spec 新增决策编号：D167–D173。**

**基线**：`origin/main` @ `62d4cb7f`（2026-12-02，包含 P1c-6 PR #221），工作分支 `drawing/p2a-golden-wave`。
`CONTRACT_VERSION = "1.15"`，`PRAGMA user_version = 8`，Catalyst 基线：总数 **2117**（`.github/scripts/catalyst-total-baseline.txt`）、UIKit-gated **116** 行（`.github/scripts/catalyst-uikit-baseline.txt`）。

> **治理说明**：本片遵循当前仓库最新治理（`README.md`、`~/.gemini/config/GEMINI.md`、`Workflow Routing V1.0.0`、`Review Routing V1.7.1`、`Superpowers`），`Workflow Routing` 分级为 **W3 — Full**。PR #213/#214 已退役旧项目级流程（原 `AGENTS.md`/`CLAUDE.md`、三 Hat `SIGNOFF`、`codex-attest.sh`、强制中文非编码者验收清单等），本 spec 仅继承上游 spec 中的产品定义、技术约束与测试纪律。

---

## 0. 本片是什么、现状代码事实与用户拍板决议

**一句话**：在 P1c 已建成的四处登记、样式矩阵、节点投影/拖动与多锚提交底座之上，交付 P2 前半切片（**P2a**）——泛化 `DrawingDefaultStyle.projected(for:)` 支持非 `.straight` 工具默认回落，落地 **黄金率 `GoldenRatioTool`（2 锚）** 与 **波浪尺 `WaveRulerTool`（3 锚）** 两个多比例线测量工具、共用 **两列对齐「比例 + 股价」标注排版纯函数 `DrawingRatioLabelLayout`**，并将 `DrawingTypeOverlay` 扩充为紧凑单行 7 工具图标。

### 0.1 已核实的代码现状事实（`origin/main` @ `62d4cb7f`）

| # | 事实 | 出处（`ios/Contracts/` 起） |
|---|---|---|
| F1 | `CONTRACT_VERSION = "1.15"`；`.golden` 与 `.wave` 已在 `DrawingToolType` 声明，`DrawingToolType.implemented` 当前为 5 工具 `[.horizontal, .trend, .channel, .rect, .polyline]` | `Models/Models.swift:7, 39, 46` |
| F2 | `DrawingDefaultStyle.projected(for:)` 当前在 `!DrawingStyleAvailability.isRenderableSubType(out.lineSubType, toolType: toolType)` 时硬编码 `out.lineSubType = .straight`，无法服务不支持 `.straight` 的 `.golden` / `.wave` | `Models/DrawingEnums.swift:60-68` |
| F3 | 四处登记当前均为 5 工具：`DrawingToolRegistry.tools`、`DrawingToolType.implemented`、`DrawingStyleAvailability.styleRules`、`DrawingNodeGeometry.toolsWithNodes`；`DrawingToolStyleMatrixGuardTests` 的 `t2_singleSourceOfTruth` 钉死 `DrawingStyleAvailability.swift` 内 `styleRules[` 查表出现恰好 `5` 处 | `Drawing/DrawingToolRegistry.swift:10-16`、`Drawing/DrawingStyleAvailability.swift:28-54`、`Drawing/DrawingNodeGeometry.swift:33`、`Tests/.../DrawingToolStyleMatrixGuardTests.swift:27-28` |
| F4 | `DrawingLabelLayout.labelContent` 首行 `guard drawing.toolType == .horizontal else { return nil }`，且 `KLineView+Drawing.drawDrawings` 仅针对 `.horizontal` 做单串文本绘制 | `Drawing/DrawingLabelLayout.swift:65-76`、`Render/KLineView+Drawing.swift:33-53` |
| F5 | `DrawingPendingGeometry.elements` 对任意 `pendingAnchors` 逐点投影并在相邻有效锚对间按 `.segment` 裁剪连线（1 锚 1 mark/0 seg、2 锚 2 marks/1 seg），配合 `DefaultDrawingInputController.shouldCommit` 天然满足波浪尺 D106 中间态 | `Drawing/DrawingPendingGeometry.swift:32-90`、`Drawing/DefaultDrawingInputController.swift:41-47` |
| F6 | `DrawingTypeOverlay` 当前 `HStack(spacing: 12)`、每钮 `40×32pt`、左右 `padding(.horizontal, 12)`，外层 `ChartPanelsContainer` 还有左右各 `8pt` padding；390pt 屏宽下可用内容宽仅 `350pt`，扩到 7 工具 + `⇅` 会达到 `396pt` 必然溢出 | `UI/DrawingTypeOverlay.swift:26-52`、`UI/TrainingView.swift:947` |
| F7 | 既有测试中多处以 `.golden` 作为「未实现工具桩」（`DrawingToolStyleMatrixTests`、`DrawingDefaultStyleSanitizeTests`、`DrawingObjectStyleEditTests`、`DrawingEditDurabilityGateTests`、`DrawingNodeGeometryTests`、`NodeDragPreconditionsTests`、`UpdateDrawingAnchorTests`、`DefaultDrawingInputControllerTests`、`TrendLineEditRouterTests`、`DrawingUndoStackTests`、`DrawingEditRouterTests`、`TrainingEngineDrawingSessionTests`、`ChartContainerViewDrawingSessionTests`、`KLineViewCompileTests`），接入 `.golden` 后须迁移到 P2b 未实现工具 `.cycle` | `Tests/KlineTrainerContractsTests/` |

### 0.2 设计比选与用户拍板决议（2026-12-02，全部采纳推荐方案 A）

1. **`projected(for:)` 对 `.golden` / `.wave` 的默认回落线型（当 `defaultStyle.lineSubType == .straight` 时）**
   - **方案 A（拍板采纳）**：统一回落 **`.segment`**（局部线段 / 鱼骨态，默认落线不横穿右缘遮挡未来 K 线，与 mockup 先线段后射线的展示顺序一致）。仅在消费/展示投影时回落，不改写规范 `defaultStyle.lineSubType`，保持跨工具无损往返（D149/Q18）。
   - **方案 B（未采）**：统一回落 `.ray`。
2. **`.golden` / `.wave` 在 `.ray` 模式下的「左」标注选项**
   - **方案 A（拍板采纳）**：严格按母 spec §3.1 表格，`.ray` 与 `.segment` 下 `隐藏 / 左 / 右` 均可选（仅 `显示` 灰）。`.ray + .right` 在主图右缘贴线上方两列右对齐；`.ray + .left` 靠射线左端起点 `minX` 贴线上方两列左对齐（超右缘时整体夹回 `mainChartFrame`）。
   - **方案 B（未采）**：像水平线一样在 `.ray` 下禁用 `.left`。
3. **黄金率 `GoldenRatioTool` 的 `.ray` 左端起点与退化边界**
   - **方案 A（拍板采纳）**：`.ray` 左端起点取 **`min(x1, x2)`** 向右延至 `frame.maxX`（再按 `max(frame.minX, ...)` 裁剪），保证无论从左往右还是从右往左画，两个节点（0 与 1.0）都落在线上不悬空。`p1.price == p2.price`（零价差）fail-closed 不可见；`.segment` 下 `x1 == x2` fail-closed 不可见，`.ray` 下 `x1 == x2` 且 `< frame.maxX` 允许可见。
   - **方案 B（未采）**：固定取 `x1` 作为射线左端起点。
4. **波浪尺 `WaveRulerTool` 的鱼骨半宽、连接线命中与恒定虚线**
   - **4a 鱼骨半宽 = 方案 A（拍板采纳）**：`.segment` 模式采用固定屏幕像素半宽 **`16pt`**（全宽 `32pt`，以 `p3.x` 为中心左右对称裁剪至 `mainChartFrame`）。
   - **4b 连接线命中 = 方案 A（拍板采纳）**：`p1-p2` 与 `p2-p3` 连接线**参与 `hitTest`**（与比例位横线、`.segment` 竖线统一按 `8pt` 容差命中，满足「所见几何皆可点选」与 D131 同源）。
   - **4c 恒定虚线与退化边界（确认采纳）**：`p1-p2`、`p2-p3` 连接线与第 0 根横线恒用 `[6, 3]` 虚线（即 `.dash1` 样式，不受 `drawing.lineStyle` 影响），颜色与线宽仍跟随 `drawing.colorToken` 与 `drawing.thickness`；第一浪 `p1.price == p2.price` 时投影跨度为 0，fail-closed 不可见。
5. **极近比例线标签防重叠与格式/字号**
   - **方案 A（拍板采纳）**：**按关键档位优先级抽稀隐藏（绝不挪离对应横线）**——纵向碰撞时保留高优先级档位、仅隐藏被压档位标签（横线照画）；比例列固定 3 位小数（`%.3f`）、股价列固定 2 位小数（`%.2f`）、等宽数字字体 `monospacedDigitSystemFont`、字号 `max(9, sanitizedFontSize(fontSize) - 4)`（默认 `fontSize=14` 时为 `10pt`）。
   - **方案 B / C（未采）**：自上而下无优先级抽稀或不做碰撞剔除。
6. **7 工具类型行布局（`DrawingTypeOverlay`，390pt / 430pt）**
   - **方案 A（拍板采纳）**：**紧凑单行**——工具钮 `36×32pt`、`spacing: 6`、左右 `padding: 10`，7 工具钮 + `⇅` 总宽 `326pt`（`390pt` 下可用宽 `354pt`，`430pt` 下 `394pt`，`375pt` 下 `339pt` 均单行齐整、样式面板高度零增长）；待 P2b（10 工具）时再切 2 行。
   - **方案 B（未采）**：本片提前拆成 2 行网格。

---

## 1. 详细技术决策（D167–D173）

### D167　`DrawingStyleAvailability` 泛化与 `DrawingDefaultStyle.projected(for:)` 跨工具回落

1. **`DrawingStyleAvailability.ToolStyleRules` 扩展**（`Drawing/DrawingStyleAvailability.swift`）：
   - 在 `ToolStyleRules` 中新增字段：`let defaultRenderableSubType: LineSubType`；
   - 现有 5 个已实现工具保持既有默认行为不变：`defaultRenderableSubType: .straight`；
   - 新增工具规则辅助函数：
     - `goldenWaveLineSubTypeEnabled(_ sub: LineSubType) -> Bool`：`sub == .ray || sub == .segment`（`.straight` 返回 `false`）；
     - `goldenWaveLabelModeEnabled(_ mode: LabelMode, lineSubType _: LineSubType) -> Bool`：`.hidden / .left / .right` 返回 `true`，`.show` 返回 `false`（`.ray` 不再灰 `.left`，严格对齐母 spec §3.1）；
   - 在 `styleRules` 中新增 `.golden` 与 `.wave` 两行：
     ```swift
     .golden: ToolStyleRules(
         renderableLineSubType: goldenWaveLineSubTypeEnabled,
         defaultRenderableSubType: .segment,
         uiLineSubTypeEnabled: goldenWaveLineSubTypeEnabled,
         labelModeEnabled: goldenWaveLabelModeEnabled
     ),
     .wave: ToolStyleRules(
         renderableLineSubType: goldenWaveLineSubTypeEnabled,
         defaultRenderableSubType: .segment,
         uiLineSubTypeEnabled: goldenWaveLineSubTypeEnabled,
         labelModeEnabled: goldenWaveLabelModeEnabled
     ),
     ```
   - 新增公开纯查询函数：
     ```swift
     public static func defaultRenderableSubType(for toolType: DrawingToolType) -> LineSubType {
         styleRules[toolType]?.defaultRenderableSubType ?? .straight
     }
     ```
   - 不变量：对任意 `t` 满足 `isRenderableSubType(defaultRenderableSubType(for: t), toolType: t) == true`；未在 `styleRules` 登记的未来/表外工具回落 `.straight`（保留既有默认语义）。
   - **守卫联动**：`DrawingStyleAvailability.swift` 内 `styleRules[` 查表处由 `5` 处增至 `6` 处，`DrawingToolStyleMatrixGuardTests.t2_singleSourceOfTruth` 计数同步更新为 `6`；`t2b_validityPredicateNotUsedByUI` 的四文件精确集合不变。

2. **`DrawingDefaultStyle.projected(for:)` 泛化**（`Models/DrawingEnums.swift:60-68`）：
   ```swift
   func projected(for toolType: DrawingToolType) -> DrawingDefaultStyle {
       var out = self
       if !DrawingStyleAvailability.isRenderableSubType(out.lineSubType, toolType: toolType) {
           out.lineSubType = DrawingStyleAvailability.defaultRenderableSubType(for: toolType)
       }
       out.labelMode = DrawingStyleAvailability.normalizedLabelMode(
           current: out.labelMode, lineSubType: out.lineSubType, toolType: toolType)
       return out
   }
   ```
   - **性质保证**：
     - 当用户在 `.horizontal` 下保留默认 `.straight`（或选 `.straight + .left`）切到 `.golden`/`.wave` 时，面板显示与落线均自动投影为 `.segment + .left`（若为 `.straight + .show` 则投影为 `.segment + .hidden`），同时 `DrawingSession.defaultStyle` 的规范值保持 `.straight` 不被改写；切回 `.horizontal`/`.trend` 时仍恢复 `.straight`，保持跨工具无损往返（D149/Q18）；
     - 保持 `projected(for:)` **不夹取 `thickness`**，让 `withStyle(_:)` 对越域 `thickness` 的 D59 值域闸继续生效。

---

### D168　`GoldenRatioTool`（黄金率，2 锚，有节点）

新增跨平台文件 `ios/Contracts/Sources/KlineTrainerContracts/Drawing/GoldenRatioTool.swift`（仅 `import CoreGraphics`，`@MainActor public struct GoldenRatioTool: DrawingTool`）：

1. **协议契约**：
   - `public static var type: DrawingToolType { .golden }`
   - `public var requiredAnchors: ClosedRange<Int> { 2...2 }`
   - `private static let hitTolerance: CGFloat = 8`
   - 7 档比例与优先级（数值越小优先级越高，供碰撞抽稀使用，声明为 `nonisolated static`）：
     - `nonisolated static let ratios: [(ratio: Double, priority: Int)] = [(0.0, 0), (0.191, 5), (0.382, 4), (0.5, 2), (0.618, 3), (0.809, 6), (1.0, 1)]`
2. **D3 硬约束价格计算**：
   - 第一锚 `a0` 永远为 `0` 基准，第二锚 `a1` 永远为 `1.0`（无论 `a1.price > a0.price` 或 `a1.price < a0.price`）：
     - `r == 0.0 ? a0.price : (r == 1.0 ? a1.price : a0.price + (a1.price - a0.price) * r)`
3. **统一可见几何纯函数 `nonisolated static func visibleGeometry(for:mapper:) -> VisibleGeometry?`**（`render` / `hitTest` / `isVisible` / 标注布局四者唯一共用，D131；显式 `nonisolated static` 对齐 `HorizontalLineTool.visibleGeometry` 与 `TrendLineTool.clipSegmentPoints` 先例，避免 `@MainActor` 传染）：
   - `struct LevelLine: Equatable { let ratio: Double; let price: Double; let priority: Int; let y: CGFloat; let start: CGPoint; let end: CGPoint }`
   - `struct VisibleGeometry: Equatable { let minX: CGFloat; let maxX: CGFloat; let lines: [LevelLine] }`
   - **前置校验（fail-closed）**：
     - `guard drawing.anchors.count >= 2 else { return nil }`
     - `guard drawing.lineSubType == .segment || drawing.lineSubType == .ray else { return nil }`（`.straight` fail-closed）
     - `let frame = mapper.viewport.mainChartFrame; guard frame.width > 0, frame.height > 0 else { return nil }`
     - `let a0 = drawing.anchors[0], a1 = drawing.anchors[1]`
     - 溢出校验：`!a0.candleIndex.subtractingReportingOverflow(startIdx).overflow` 且 `!a1.candleIndex.subtractingReportingOverflow(startIdx).overflow`
     - 价格有限且非退化：`a0.price.isFinite && a1.price.isFinite && a0.price != a1.price`
     - `let x1 = mapper.indexToX(a0.candleIndex), x2 = mapper.indexToX(a1.candleIndex)`，`guard x1.isFinite && x2.isFinite else { return nil }`
   - **水平区间裁剪**：
     - `.segment`：`let rawMin = min(x1, x2), rawMax = max(x1, x2); guard rawMax > rawMin else { return nil }`；裁剪 `minX = max(frame.minX, rawMin)`, `maxX = min(frame.maxX, rawMax); guard maxX > minX else { return nil }`；
     - `.ray`：`let rawStart = min(x1, x2); guard rawStart < frame.maxX else { return nil }`；`minX = max(frame.minX, rawStart)`, `maxX = frame.maxX; guard maxX > minX else { return nil }`；
   - **纵向过滤**：遍历 7 档比例计算 `price` 与 `y = mapper.priceToY(price)`，仅保留 `y.isFinite && y >= frame.minY && y <= frame.maxY` 的水平线段 `(CGPoint(x: minX, y: y), CGPoint(x: maxX, y: y))`。若 `lines.isEmpty` 则返回 `nil`。
4. **渲染、命中与可见性（D108）**：
   - `render(ctx:mapper:drawing:scheme:isSelected:)`：`_ = isSelected`（绝不变蓝）；`ctx.saveGState(); defer { ctx.restoreGState() }; ctx.clip(to: frame)`；7 条水平线统一使用用户所选 `DrawingColorResolver.resolve(drawing.colorToken, scheme: scheme)`、`HorizontalLineTool.lineWidth(forThickness: drawing.thickness)` 与 `HorizontalLineTool.dashPattern(for: drawing.lineStyle)` 描边 `geom.lines`（有意不采用 mockup `:1655-1672` 示意稿的蓝/灰双色主辅区分，与母 spec §3/§5.5 一致；仅波浪尺因母 spec §5.6 明文要求而对连接线与第 0 根采用恒定虚线例外）；
   - `hitTest(point:mapper:drawing:)`：任一 `line` 满足 `TrendLineTool.distanceFromPoint(point, toSegmentStart: line.start, end: line.end) <= hitTolerance` 返回 `true`；
   - `isVisible(drawing:mapper:)`：`Self.visibleGeometry(for: drawing, mapper: mapper) != nil`。

---

### D169　`WaveRulerTool`（波浪尺，3 锚，有节点）

新增跨平台文件 `ios/Contracts/Sources/KlineTrainerContracts/Drawing/WaveRulerTool.swift`（仅 `import CoreGraphics`，`@MainActor public struct WaveRulerTool: DrawingTool`）：

1. **协议契约与常量**：
   - `public static var type: DrawingToolType { .wave }`
   - `public var requiredAnchors: ClosedRange<Int> { 3...3 }`
   - `private static let hitTolerance: CGFloat = 8`
   - `nonisolated public static let fishboneHalfWidth: CGFloat = 16`（`.segment` 鱼骨短横线半宽，全宽 `32pt`）
   - `nonisolated public static var constantDashPattern: [CGFloat] { HorizontalLineTool.dashPattern(for: .dash1) }`（`[6, 3]`，供 `p1-p2`、`p2-p3` 与第 0 根横线恒定使用）
   - 9 档比例与优先级：
     `nonisolated static let ratios: [(ratio: Double, priority: Int)] = [(0.0, 0), (0.382, 7), (0.5, 5), (0.618, 3), (1.0, 1), (1.382, 8), (1.5, 6), (1.618, 4), (2.0, 2)]`
2. **D4 硬约束价格计算**：
   - 第一浪方向 `wave1Delta = a1.price - a0.price`（`p2 > p1` 向上，`p2 < p1` 向下）；
   - 第三锚 `a2` 永远为 `0` 基准：
     - `r == 0.0 ? a2.price : a2.price + wave1Delta * r`
3. **统一可见几何纯函数 `nonisolated static func visibleGeometry(for:mapper:) -> VisibleGeometry?`**（`render` / `hitTest` / `isVisible` / 标注布局四者唯一共用，D131；显式 `nonisolated static` 避免 `@MainActor` 传染）：
   - `struct LevelLine: Equatable { let ratio: Double; let price: Double; let priority: Int; let isConstantDashed: Bool; let y: CGFloat; let start: CGPoint; let end: CGPoint }`
   - `struct VisibleGeometry: Equatable { let connectorSegments: [(start: CGPoint, end: CGPoint)]; let spineSegment: (start: CGPoint, end: CGPoint)?; let lines: [LevelLine] }`
   - **前置校验（fail-closed）**：
     - `guard drawing.anchors.count >= 3 else { return nil }`
     - `guard drawing.lineSubType == .segment || drawing.lineSubType == .ray else { return nil }`（`.straight` fail-closed）
     - `let frame = mapper.viewport.mainChartFrame; guard frame.width > 0, frame.height > 0 else { return nil }`
     - 3 锚溢出校验（`subtractingReportingOverflow(startIdx)`）；
     - 价格有限且第一浪非零幅：`a0.price.isFinite && a1.price.isFinite && a2.price.isFinite && a0.price != a1.price`；
     - 3 锚点屏幕坐标 `p1, p2, p3` 有限。
   - **连接线（`p1-p2`, `p2-p3`）**：
     - 对 `(p1, p2)` 与 `(p2, p3)` 分别调 `TrendLineTool.clipSegmentPoints(p1: ..., p2: ..., subType: .segment, frame: frame)`，非 `nil` 收入 `connectorSegments`（退化重合段自然跳过）。
   - **比例横线（`lines`）**：
     - 计算水平区间 `(minX, maxX)`：
       - `.segment`：`let rawMin = p3.x - fishboneHalfWidth, rawMax = p3.x + fishboneHalfWidth`，裁剪到 `[frame.minX, frame.maxX]`（若 `maxX > minX` 则有效）；
       - `.ray`：若 `p3.x < frame.maxX`，`minX = max(frame.minX, p3.x)`, `maxX = frame.maxX`（若 `maxX > minX` 则有效）；
     - 若水平区间有效，遍历 9 档比例，保留 `y = mapper.priceToY(price)` 有限且在 `[frame.minY, frame.maxY]` 内的水平线；`ratio == 0.0` 标 `isConstantDashed = true`，其余 8 档为 `false`。
   - **竖直标尺线（`spineSegment`）**：
     - `.ray` 模式：`spineSegment = nil`（竖线不显示）；
     - `.segment` 模式：从第 0 档（`y0 = mapper.priceToY(a2.price)`）到第 2.0 档（`y2 = mapper.priceToY(a2.price + wave1Delta * 2.0)`）的竖线段 `(CGPoint(x: p3.x, y: y0), CGPoint(x: p3.x, y: y2))` 经 `TrendLineTool.clipSegmentPoints(..., subType: .segment, frame: frame)` 裁剪。
   - **整条可见判据**：`!connectorSegments.isEmpty || spineSegment != nil || !lines.isEmpty`。
4. **渲染、命中与画制中间态**：
   - `render(ctx:mapper:drawing:scheme:isSelected:)`：`_ = isSelected`（D108）；`ctx.clip(to: frame)`；颜色统一取 `DrawingColorResolver.resolve(drawing.colorToken, scheme: scheme)`、线宽统一取 `HorizontalLineTool.lineWidth(forThickness: drawing.thickness)`；
     - **恒定虚线组**（无视 `drawing.lineStyle`）：`ctx.setLineDash(phase: 0, lengths: Self.constantDashPattern)`，绘制 `geom.connectorSegments` 与 `geom.lines.filter(\.isConstantDashed)`；
     - **用户线样式组**：`let userDash = HorizontalLineTool.dashPattern(for: drawing.lineStyle)`，`ctx.setLineDash(phase: 0, lengths: userDash)`，绘制 `geom.spineSegment`（若有）与 `geom.lines.filter { !$0.isConstantDashed }`。
   - `hitTest`：遍历 `geom.lines`、`geom.spineSegment`（若有）与 `geom.connectorSegments`，任一段满足 `TrendLineTool.distanceFromPoint(...) <= hitTolerance` 返回 `true`；
   - `isVisible`：`Self.visibleGeometry(for: drawing, mapper: mapper) != nil`；
   - **3 锚中间态（D106）**：复用 `DrawingPendingGeometry.elements` + `DefaultDrawingInputController.shouldCommit`——1 锚显 1 点、2 锚显 2 点 + `p1-p2` 连线不成尺、3 锚达标提交成形并自动选中。

---

### D170　共用两列对齐「比例 + 股价」标注排版纯函数 `DrawingRatioLabelLayout`

新增跨平台文件 `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingRatioLabelLayout.swift`（仅 `import Foundation` + `import CoreGraphics`，host 可测，不修改既有水平线 `DrawingLabelLayout`）：

1. **输入与输出值类型**：
   ```swift
   public struct RatioLabelItem: Equatable, Sendable {
       public let ratio: Double
       public let price: Double
       public let lineY: CGFloat
       public let lineMinX: CGFloat
       public let lineMaxX: CGFloat
       public let priority: Int
   }

   public struct RatioLabelRowPlacement: Equatable, Sendable {
       public let ratioText: String
       public let priceText: String
       public let ratioOrigin: CGPoint
       public let priceOrigin: CGPoint
       public let rowBounds: CGRect
   }

   public struct RatioLabelBatch: Equatable, Sendable {
       public let mode: LabelMode      // 仅 .left / .right
       public let subType: LineSubType // 仅 .segment / .ray
       public let items: [RatioLabelItem]
   }
   ```
2. **格式与字号规范**（全部 `DrawingRatioLabelLayout` 静态方法显式声明 `nonisolated public static` 或 `nonisolated static`，与 `DrawingLabelLayout` 一致、无 `@MainActor` 隔离）：
   - `ratioFontSize(from rawFontSize: Int) -> CGFloat`：`max(9, DrawingLabelLayout.sanitizedFontSize(rawFontSize) - 4)`（先经过 `sanitizedFontSize` `8...48` 夹取再减 4 并保底 `9pt`，默认 `14` → `10pt`）；
   - `formatRatio(_ r: Double) -> String`：`String(format: "%.3f", r)`（统一 3 位小数：`0.000`…`2.000`）；
   - `formatPrice(_ p: Double) -> String`：`String(format: "%.2f", p)`（统一 2 位小数；`%.2f` 不前导补零，配合列内右对齐 + `monospacedDigitSystemFont` 即可满足 mockup `:2862` 的等宽数字与小数点纵向对齐要求，同时避免低价股出现 `0012.50` 冗余前导零）；
   - `batch(for drawing: DrawingObject, mapper: CoordinateMapper) -> RatioLabelBatch?`：
     - `guard drawing.toolType == .golden || drawing.toolType == .wave else { return nil }`
     - `guard drawing.labelMode == .left || drawing.labelMode == .right else { return nil }`（`.hidden` / `.show` 返回 `nil`）
     - `guard drawing.lineSubType == .segment || drawing.lineSubType == .ray else { return nil }`
     - 从 `GoldenRatioTool.visibleGeometry` / `WaveRulerTool.visibleGeometry` 提取 `lines` 映射为 `[RatioLabelItem]`，若为空返回 `nil`。
3. **两列对齐与碰撞抽稀纯函数 `nonisolated public static func layout(items:mode:subType:mainChartFrame:measure:) -> [RatioLabelRowPlacement]`**：
   - 常量：`colGap = 6`, `edgeGap = 4`, `lineVerticalGap = 2`, `rowCollisionPadding = 1`；
   - 门控：`guard mode == .left || mode == .right, subType == .segment || subType == .ray, !items.isEmpty, mainChartFrame.width > 0, mainChartFrame.height > 0 else { return [] }`；
   - 逐项测量 `rSize = measure(ratioText)`、`pSize = measure(priceText)`，校验 `rSize.width/height` 与 `pSize.width/height` 均有限且非负（否则跳过/fail-closed）；定义单行高度 **`rowH = max(rSize.height, pSize.height)`**（须满足 `rowH > 0 && rowH <= mainChartFrame.height`，否则跳过该行）；汇总统一列宽 `colRatioWidth = max(rSize.width)`、`colPriceWidth = max(pSize.width)`、`blockWidth = colRatioWidth + colGap + colPriceWidth`；若 `blockWidth > mainChartFrame.width` 则 fail-closed 返回 `[]`；
   - **行槽内两列垂直居中对齐**：对每行确定的槽顶 `y`，`ratioOrigin.y = y + (rowH - rSize.height) / 2`、`priceOrigin.y = y + (rowH - pSize.height) / 2`，`rowBounds = CGRect(x: blockMinX, y: y, width: blockWidth, height: rowH)`；
   - **四象限精确排布（两列内侧比例、外侧股价；列内右对齐以对齐小数点与位数）**：
     - **`.segment + .right`**（横线右端外侧、与横线同高）：
       - `rawBlockMinX = item.lineMaxX + edgeGap`
       - `blockMinX = min(max(rawBlockMinX, mainChartFrame.minX), mainChartFrame.maxX - blockWidth)`
       - 比例列（内侧左）：`ratioOrigin.x = blockMinX + (colRatioWidth - rSize.width)`
       - 股价列（外侧右）：`priceOrigin.x = blockMinX + colRatioWidth + colGap + (colPriceWidth - pSize.width)`
       - `y = min(max(item.lineY - rowH / 2, mainChartFrame.minY), mainChartFrame.maxY - rowH)`（显式极边缘例外：`.segment` 标签通常位于横线端头外侧、与横线水平错开不压线——除非 X 夹取生效，此时为保证标签可见且留在主图框内允许与线端水平重叠；同样当 `lineY` 距主图顶/底缘不足 `rowH / 2`（约 `5pt`）时允许夹入 `[mainChartFrame.minY, mainChartFrame.maxY - rowH]`，最大偏移 `≤ rowH / 2` 以免极值 K 线处 `0.000`/`1.000` 标注丢失；碰撞抽稀仍严守「只隐藏次级标签、绝不跨行推开」）
     - **`.segment + .left`**（横线左端外侧、与横线同高，镜像）：
       - `rawBlockMinX = item.lineMinX - edgeGap - blockWidth`
       - `blockMinX = min(max(rawBlockMinX, mainChartFrame.minX), mainChartFrame.maxX - blockWidth)`
       - 股价列（外侧左）：`priceOrigin.x = blockMinX + (colPriceWidth - pSize.width)`
       - 比例列（内侧右、贴线）：`ratioOrigin.x = blockMinX + colPriceWidth + colGap + (colRatioWidth - rSize.width)`
       - `y` 与上述 `.segment + .right` 同款极边缘例外规则
     - **`.ray + .right`**（主图右缘、贴线上方防压线）：
       - `blockMinX = max(mainChartFrame.minX, mainChartFrame.maxX - edgeGap - blockWidth)`
       - 比例列（内侧左）+ 股价列（外侧右、贴右缘）同 `.segment + .right`；
       - `y`：先试上方 `aboveY = item.lineY - lineVerticalGap - rowH`（`>= mainChartFrame.minY` 且 `aboveY + rowH <= mainChartFrame.maxY`）；放不下再试下方 `belowY = item.lineY + lineVerticalGap`（`belowY + rowH <= mainChartFrame.maxY`）；上下都放不下则 fail-closed 跳过该行（绝不压线，不做 y-clamp）。
     - **`.ray + .left`**（射线左端起点 `lineMinX + edgeGap`、贴线上方防压线）：
       - `rawBlockMinX = item.lineMinX + edgeGap`
       - `blockMinX = min(max(rawBlockMinX, mainChartFrame.minX), mainChartFrame.maxX - blockWidth)`
       - 比例列（内侧左，贴起点）+ 股价列（外侧右）同 `.segment + .right`；
       - `y` 同 `.ray + .right`（先试线上方、放不下试下方、双侧都不下跳过）。
   - **极近比例线防重叠抽稀**：
     - 先按 `(priority ASC, lineY ASC)` 排序；
     - 依次计算候选行 `rowBounds = CGRect(x: blockMinX, y: y, width: blockWidth, height: rowH)`，若与已采纳任一行的 `rowBounds` 在 `[existing.minY - rowCollisionPadding, existing.maxY + rowCollisionPadding]` 存在纵向重叠（即 `!(candidate.maxY + padding <= existing.minY || candidate.minY >= existing.maxY + padding)`），则跳过该次级标签（不挪离横线）；
     - 返回最终采纳集合按 `lineY ASC` 排序，保证绘制序从上到下确定。
4. **`KLineView+Drawing.swift` 薄分发接入**：
   - 在 `drawDrawings` 既有 `.horizontal` 块之后新增 `.golden / .wave` 分支：
     - 调用 `DrawingRatioLabelLayout.batch(for: drawing, mapper: mapper)`；
     - 使用 `UIFont.monospacedDigitSystemFont(ofSize: DrawingRatioLabelLayout.ratioFontSize(from: drawing.fontSize), weight: .regular)` 与 `DrawingColorResolver.resolve(drawing.textColorToken, scheme: scheme)` 构建属性字典；
     - 调用 `DrawingRatioLabelLayout.layout(...)` 得到 `[RatioLabelRowPlacement]`，并用 `UIGraphicsPushContext(ctx)` + `defer { UIGraphicsPopContext() }` 机械绘制 `row.ratioText`（`at: row.ratioOrigin`）与 `row.priceText`（`at: row.priceOrigin`）。UIKit 层零排版决策。

---

### D171　四处登记扩为 7 工具 + `DrawingTypeOverlay` 紧凑单行 7 图标

1. **四处登记等价扩为 7 工具** `[.horizontal, .trend, .channel, .rect, .polyline, .golden, .wave]`：
   - `DrawingToolRegistry.tools`（`Drawing/DrawingToolRegistry.swift`）：加入 `.golden: GoldenRatioTool()`、`.wave: WaveRulerTool()`；
   - `DrawingToolType.implemented`（`Models/Models.swift:46`）；
   - `DrawingStyleAvailability.styleRules`（`Drawing/DrawingStyleAvailability.swift:28-54`）；
   - `DrawingNodeGeometry.toolsWithNodes`（`Drawing/DrawingNodeGeometry.swift:33`）。
2. **`DrawingTypeOverlay` 紧凑单行 7 工具布局**（`UI/DrawingTypeOverlay.swift`）：
   - 工具列表扩为 `[DrawingToolType.horizontal, .trend, .channel, .rect, .polyline, .golden, .wave]`；
   - `HStack(spacing: 6)`、按钮 `.frame(width: 36, height: 32)`、`.padding(.horizontal, 10)`、`.padding(.vertical, 6)`、`Spacer(minLength: 0)`、右侧 `⇅` 保留 `.frame(width: 32, height: 32)`；
   - **宽度算术验证**：7 钮 (`7 × 36 = 252pt`) + `⇅` (`32pt`) + 7 间距 (`7 × 6 = 42pt`) = **`326pt`**：
     - `390pt` 屏宽：扣 `ChartPanelsContainer` 左右 `8×2 = 16pt` 与 `DrawingTypeOverlay` 左右 `10×2 = 20pt` → 可用 `354pt > 326pt`（余 `28pt`）；
     - `430pt` 屏宽：可用 `394pt > 326pt`（余 `68pt`）；
     - `375pt` 屏宽：可用 `339pt > 326pt`（余 `13pt`）；
     - 样式面板总高度与 5 工具期完全一致，不额外遮挡主图。
   - **图标与无障碍标签**（对齐 mockup `:214-215`）：
     - `.golden`：`Canvas 16×16`，三条由长到短左对齐水平线（`y = 0.22, 0.50, 0.78`，宽度 `0.12→0.88`, `0.12→0.62`, `0.12→0.38`），`.accessibilityLabel("黄金率")`；
     - `.wave`：`Canvas 16×16`，左侧三点折线（`(0.12, 0.85) → (0.36, 0.25) → (0.58, 0.58)`）+ 右侧两条比例横线（`x: 0.58→0.88` 位于 `y=0.58` 与 `y=0.30`），`.accessibilityLabel("波浪尺")`；
     - 严格遵守 `DrawingInteractionUISourceGuardTests`：零 `activeDrawingTool` 标识符、保留 `let isLit = isDrawMode && activeTool == t` 与三态 `.accessibilityValue`。

---

### D172　节点投影、拖动、选中编辑与撤销兼容性

1. **既有链路全复用**：
   - 黄金率 2 锚、波浪尺 3 锚均在 `DrawingNodeGeometry.toolsWithNodes` 中，自动复用 `DrawingNodeGeometry.marks` / `hitTestNode`、`DrawingNodeRenderer`（同色实心圆核 + 选点外环靶标，D107/Q20）、`DrawingEditRouter`（选中 / 样式编辑 / 锁定 / 普通二选一删除确认 / 深度 1 主撤销栈）。
2. **多节点拖动防退化守卫（复用 `DrawingNodeDrag`）**：
   - `DrawingNodeDrag.producesRealNode` 通过 `tool.isVisible(drawing: candidate, mapper: mapper)` 判定候选锚是否合法：
     - **黄金率**：拖动 `p1` 或 `p2` 跨过对方价格时自动翻转基准方向（第一锚仍恒为 0）；若拖至同价或 `.segment` 同 x 导致 `isVisible == false`，`DrawingNodeDrag.draggedAnchor` 自动夹回最后合法邻位，绝不产出退化零幅黄金率；
     - **波浪尺**：拖动 `p1` 或 `p2` 跨过对方价格时实时反转第一浪方向（`p3` 竖线与比例投射同步掉头）；拖至 `p1.price == p2.price` 时 `isVisible == false` 并自动夹回；拖动 `p3` 平移 `0` 基准位并重算 9 档价位，无须改 `DrawingNodeDrag`。

---

### D173　契约与迁移状态

- **`CONTRACT_VERSION` 维持 `"1.15"`，不变。**
- **`PRAGMA user_version` 维持 `8`，无任何 DB 迁移，不动 `Models.swift` 中的版本常量与训练组契约。**
- 依据：`.golden` 与 `.wave` 已在 `DrawingToolType` 声明，2 锚 / 3 锚复用既有 `anchors` JSON 数组与 `DrawingObject` 样式字段。

---

## 2. 本片范围边界（做 / 不做）与并行隔离禁区

### 2.1 做
1. `DrawingStyleAvailability` 泛化 `defaultRenderableSubType` 与 `DrawingDefaultStyle.projected(for:)` 跨工具回落（`.segment`），保持规范 `defaultStyle` 无损往返。
2. `GoldenRatioTool`（2 锚、D3 第一锚=0、`.segment`/`.ray` 左端 `min(x1,x2)`、7 档水平线、同源 `visibleGeometry`）。
3. `WaveRulerTool`（3 锚、D4 第三锚=0 & 竖线方向=第一浪方向、`.segment` 鱼骨 `±16pt`+竖线 vs `.ray` 隐藏竖线、恒定 `[6,3]` 虚线、连接线参与 `hitTest`、D106 3 锚中间态）。
4. `DrawingRatioLabelLayout` 共用两列对齐「比例 + 股价」纯函数（比例离线最近、列内右对齐、`.segment` 同高 vs `.ray` 贴线上方、关键档优先级防重叠抽稀）+ `KLineView+Drawing` 薄分发绘制。
5. 四处登记扩为 7 工具 + `DrawingTypeOverlay` 紧凑单行 7 图标（390pt/430pt/375pt 不溢出）。
6. 全部受影响既有测试与源码守卫同步 + P2a 核心测试 + 三项 iOS 验证（含 Catalyst 基线同步）。

### 2.2 不做
- ⛔ **P2b**：不做周期线（`cycle`）、斐波那契（`fib`）、时间尺（`timeRuler`）、无节点拖线手势、横向 K 线中心吸附。
- ⛔ **P3–P6**：不做文字标注（`text`）、局部放大镜与吸附（P4）、复盘集成（P5）、主页全局画线设置（P6）。
- ⛔ **不做 `CONTRACT_VERSION` bump / DB 迁移**（D173）。

### 2.3 并行隔离禁区（轨道 B / C / D 占用）
- 不得修改 `Models.swift` 中的 `CONTRACT_VERSION`（只改 `DrawingToolType.implemented`）；
- 不得修改 `DefaultTrainingSetReader.swift`、`PreviewTrainingSetReader.swift`、`DefaultZipExtractor.swift`、`DownloadAcceptanceRunner.swift`、`TrainingSessionCoordinator.swift` 中与训练组版本/读取相关的代码；
- 不得修改 `backend/**`、`docs/runbooks/**`、`docs/governance/**`、`kline_trainer_*`。

---

## 3. 既有测试与源码守卫同步清单（全量 19 项）

| # | 文件（`ios/Contracts/Tests/` 起） | 现断言内容 | 本片翻新后的断言 |
|---|---|---|---|
| 1 | `KlineTrainerContractsTests/Drawing/DrawingToolTypeCaseIterableTests.swift` | `implemented == 5 工具` | 更新为 7 工具（加入 `.golden, .wave`） |
| 2 | `KlineTrainerContractsTests/Drawing/DrawingUndoStackTests.swift` | `:220-222` 用 `.golden` 测 `beginDrawingSession` 未实现早退 | 未实现桩改迁 `.cycle`（前提 `!implemented.contains(.cycle)`） |
| 3 | `KlineTrainerContractsTests/Drawing/DrawingToolStyleMatrixTests.swift` | 表内 5 工具、表外 8 工具（`8*3==24`, `8*12==96`） | 更新为表内 7 工具、表外 6 工具（`6*3==18`, `6*12==72`），补充 `.golden`/`.wave` 逐格断言：`renderableLineSubType`/`uiLineSubTypeEnabled`（`.ray/.segment` true, `.straight` false）、`defaultRenderableSubType == .segment`、`labelModeEnabled`（`.hidden/.left/.right` true, `.show` false，`.ray` 下 `.left` 仍 true） |
| 4 | `KlineTrainerContractsTests/Drawing/DrawingToolStyleMatrixGuardTests.swift` | `:28` 钉死 `styleRules[` 恰好 `5` 处 | 同步更新为 `6` 处（新增 `defaultRenderableSubType(for:)` 查表），`t2b` 四文件精确集合不变 |
| 5 | `KlineTrainerContractsTests/Drawing/DrawingObjectStyleEditTests.swift` | `:58-72, 99-105, 127-128` 用 `.golden` 作未实现工具桩 | 未实现桩改迁 `.cycle`；补 `.golden`/`.wave` 为 `isEditableToolType == true`、`.straight` 被 `withStyle` 拒、`.ray + .left` 原样保留、`.show` 归 `.hidden` |
| 6 | `KlineTrainerContractsTests/Drawing/DrawingNodeGeometryTests.swift` | `toolsWithNodes == 5 工具`；`:127-134` 用 `.golden` 测未登记无节点 | 更新为 7 工具全集；未登记桩改迁 `.cycle`；补 `.golden` 2 锚与 `.wave` 3 锚节点投影（含出屏代理下标） |
| 7 | `KlineTrainerContractsTests/Drawing/DrawingDefaultStyleSanitizeTests.swift` | `:40-59` 用 `.golden` 测未注册工具原样保留 | 未注册桩改迁 `.cycle`；补 `.golden`/`.wave` 双半测试（`.straight` 回落 `.segment`、`.show` 归 `.hidden`、`.ray+.left` 保留且不改写规范 `defaultStyle`） |
| 8 | `KlineTrainerContractsTests/Drawing/DrawingEditDurabilityGateTests.swift` | `:127-131, 265-284` 用 `.golden` 测未实现保存与不可命中 | 未实现桩改迁 `.cycle`；`L8` 追加 `.golden`/`.wave` 已注册且可命中校验 |
| 9 | `KlineTrainerContractsTests/Drawing/DrawingEditRouterTests.swift` | `:343-356` 用 `.golden` 测未实现不可编辑 | 未实现桩改迁 `.cycle` 保持同语义 |
| 10 | `KlineTrainerContractsTests/Drawing/NodeDragPreconditionsTests.swift` | `:117-121` 用 `.golden` 测未实现不可拖动 | 未实现桩改迁 `.cycle` 保持同语义 |
| 11 | `KlineTrainerContractsTests/Drawing/UpdateDrawingAnchorTests.swift` | `:177-192` 用 `.golden` 测 `updateDrawingAnchor` 拒绝 | 未实现桩改迁 `.cycle` 保持同语义 |
| 12 | `KlineTrainerContractsTests/Drawing/DefaultDrawingInputControllerTests.swift` | `:119-137` 断言 `.golden` `shouldCommit == false` | 更新为 `.golden` 2 锚提交、`.wave` 3 锚提交（2 锚 false）、未实现 `.cycle` 恒 false |
| 13 | `KlineTrainerContractsTests/Drawing/TrendLineEditRouterTests.swift` | `:34-41, 150-151` 四集等价 5 工具、未实现桩 `.golden` | 四集等价更新为 7 工具；未实现桩改迁 `.cycle` |
| 14 | `KlineTrainerContractsTests/Drawing/DrawingLabelLayoutTests.swift` | 测 `DrawingLabelLayout.labelContent` 仅水平线返回内容 | 确认 `.golden`/`.wave` 在旧 `DrawingLabelLayout.labelContent` 仍返回 `nil`（两工具走新 `DrawingRatioLabelLayout`），与水平线严格解耦 |
| 15 | `KlineTrainerContractsTests/TrainingEngineDrawingSessionTests.swift` | `:368, 384, 1149` 用 `.golden` 测未实现工具 | 改迁 `.cycle` 保持 fail-closed 契约 |
| 16 | `KlineTrainerContractsTests/Render/ChartContainerViewDrawingSessionTests.swift` | `:81-112` 用 `.golden` 模拟未实现工具 | 未实现占位改迁 `.cycle`；另补 `.golden` 2 锚与 `.wave` 3 锚逐点落锚至提交自动选中测试 |
| 17 | `KlineTrainerContractsTests/Render/KLineViewCompileTests.swift` | `:47` 断言 `KLineView.drawingTools[.golden] == nil` | 翻转为断言 `.golden` 与 `.wave` 已注册在 `KLineView.drawingTools`，而未实现 `.cycle` 仍为 `nil` |
| 18 | `KlineTrainerContractsTests/Render/DrawingTapHitShieldTests.swift` | `:182-186` 检查类型行 5 个工具标签 | 追加 `.accessibilityLabel("黄金率")` 与 `.accessibilityLabel("波浪尺")` 检查，并补 390pt/430pt 下 7 工具类型行宽度不溢出与屏蔽罩覆盖检验 |
| 19 | `KlineTrainerContractsTests/Drawing/DrawDrawingsDispatchTests.swift` | 覆盖前 5 工具 dispatch 与水平线标注 | 补 `DrawingTypeOverlay` 含 `.golden`/`.wave` 与 `DrawingStyleParams` 实例化，以及黄金率/波浪尺像素渲染、两列标注、波浪尺恒定虚线测试 |

---

## 4. 必须存在的测试与三项 iOS 验证矩阵

> **反假绿纪律**：每条测试必须校验「若被测逻辑未执行或退化，断言必红」，覆盖正向、反向与退化边界。

### 4.1 核心单元测试与集成测试清单

| 模块 / 测试套件 | 必测场景与核心断言 | 层 |
|---|---|---|
| `DrawingDefaultStyleSanitizeTests` & `DrawingToolStyleMatrixTests` | ① `projected(for: .golden)` 与 `projected(for: .wave)` 在 `.straight` 下回落 `.segment`；② `.horizontal`/`.trend`/`.channel` 仍保持 `.straight` 不受污染；③ `defaultStyle` 规范值在跨工具来回切换时无损保留（D149/Q18 双半测试）；④ `.golden`/`.wave` 在 `.ray` 与 `.segment` 下均允许 `.hidden/.left/.right`、`.show` 归 `.hidden` | host |
| `GoldenRatioToolTests` | ① `p2.price > p1.price` 与 `p2.price < p1.price` 双向均以 `p1` 为 `0` 基准、精确计算 `0 / 0.191 / 0.382 / 0.5 / 0.618 / 0.809 / 1.0` 7 档价位；② `.segment` 仅跨 `min(x1,x2)...max(x1,x2)`，`.ray` 左端取 `min(x1,x2)` 延至 `frame.maxX`；③ `.straight`、`p1.price == p2.price`、`.segment` 下 `x1 == x2` 均 fail-closed 不可见；④ `.ray` 下 `x1 == x2` 且 `< frame.maxX` 仍可见；⑤ `hitTest` 命中任一可见横线、未命中横线间空白、`isSelected` 不变蓝（D108） | host |
| `WaveRulerToolTests` | ① 第一浪向上（`p2 > p1`）与向下（`p2 < p1`）双向均以 `p3` 为 `0` 基准，精确投射 9 档价位 `0 / 0.382 / 0.5 / 0.618 / 1.0 / 1.382 / 1.5 / 1.618 / 2.0`；② `.segment` 模式 `spineSegment != nil` 且鱼骨半宽 `16pt` 左右对称裁剪；③ `.ray` 模式 `spineSegment == nil` 且各横线自 `p3.x` 向右延至 `frame.maxX`；④ 恒定虚线标记仅在 `connectorSegments` 与 `ratio == 0.0` 横线为 `true`，其余 8 档与竖线跟随用户 `lineStyle`；⑤ `hitTest` 覆盖比例位横线、`.segment` 竖线及 `p1-p2`/`p2-p3` 连接线；⑥ `.straight` 与第一浪同价 fail-closed，且 `.ray` 下 `p3.x >= frame.maxX` 时 `lines.isEmpty && spineSegment == nil`、若 `p1-p2`/`p2-p3` 仍穿过主图则 `isVisible == true` 且仅命中可见连接线（render / hitTest / isVisible 严格同源）；⑦ D106 中间态：1 锚 1 mark/0 seg，2 锚 2 marks/1 seg 且 `shouldCommit == false`，3 锚提交成形 | host |
| `DrawingRatioLabelLayoutTests` | ① 两列各自右对齐（测试不等位数价格如 `9.50` 与 `1750.00`：同批所有行 `priceOrigin.x + priceWidth` 相等、`ratioOrigin.x + ratioWidth` 相等）；② 比例离线最近镜像（`.right` 时 `ratio` 在左、`price` 在右；`.left` 时 `price` 在左、`ratio` 在右）；③ `.segment` 与横线同高，`.ray + .right` 在右缘贴线上方不溢出 4 位价，`.ray + .left` 在左端起点贴线上方且极近右缘时 clamp 回框；④ 极近比例线碰撞时按关键档优先级抽稀（如黄金率保留 `0/1.0/0.5` 隐藏 `0.191`，且不挪离横线）；⑤ `ratioFontSize` clamp 与超宽 `fail-closed` 返回 `[]` | host |
| `DrawingNodeGeometryTests` & `DrawingNodeDragGeometryTests` | ① 黄金率 2 节点、波浪尺 3 节点精确投影、近邻命中与出屏代理下标；② 拖节点实时更新：黄金率拖过对方价位翻转、波浪尺拖 `p1`/`p2` 翻转第一浪方向、拖 `p3` 平移 `0` 基准、拖至同价退化自动夹回合法邻位 | host |
| 持久化与多周期测试 | ① 零迁移往返：`.golden`（2 锚）与 `.wave`（3 锚）经 `finalize`（`RecordRepository`）、`pending`（`pending_training` & `pending_replay`）、`review`（`ReviewArchiveRepository`）三条路径存读深度相等；② 同周期不变量：`TrainingEngineInteractionTests.engineMultiPeriod()` + `.toSmaller` 下 1/2 锚 pending 切周期丢锚保工具、已提交线随周期迁面板 | host + persistence |
| UIKit 渲染与布局测试 | ① `DrawDrawingsDispatchTests`：黄金率/波浪尺亮暗模式像素渲染、波浪尺恒定 `[6,3]` 虚线不受 `lineStyle = .solid` 影响（其余比例线与竖线为实线）、两列标注文字像素渲染；② `DrawingTapHitShieldTests` + `DrawingLayoutInvariantTests`：7 工具类型行在 `390pt`/`430pt` 单行不溢出、屏蔽罩全覆盖、四态容器 `frame` 逐像素不变；③ `ChartContainerViewDrawingSessionTests`：端到端 2 锚黄金率与 3 锚波浪尺点击落锚至自动选中 | Catalyst (UIKit) |

### 4.2 三项 iOS 验证门（实施阶段全量通过后方可收口）

1. **Host `swift test`**：
   `TMPDIR=/tmp CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache swift test --disable-sandbox --package-path ios/Contracts`
2. **Mac Catalyst `xcodebuild test`（冷构建）与闸门同步**：
   - 使用 `mktemp -d` 独立 `-derivedDataPath` 运行 `-only-testing:KlineTrainerContractsTests`；
   - 按 `uikit-expected-tests.py` 更新 `.github/scripts/catalyst-uikit-baseline.txt`、并同步 `catalyst-total-baseline.txt`、`fixtures/pass-main-current.log`、`fixtures/all-passed.tests.json` 与 `catalyst-gate.test.sh`；
   - 跑通 `bash .github/scripts/catalyst-gate.sh <log>` 与 `bash .github/scripts/catalyst-gate.test.sh`。
3. **iOS app `build-for-running`**：
   `xcodebuild build -project ios/KlineTrainer/KlineTrainer.xcodeproj -scheme KlineTrainer -destination 'generic/platform=iOS Simulator' -derivedDataPath "$APP_DD" CODE_SIGNING_ALLOWED=NO` 验证 `** BUILD SUCCEEDED **`。

---

### D174　真机验收修订（2026-12-02，合入当前 PR）

根据真机/模拟器实测反馈与用户拍板决议，对 P2a 作四项定向增强：

1. **黄金率 `0`/`1.0` 基准线与选中态 `p1–p2` 引导虚线（1A = 固定 `1pt`）**：
   - `0` 与 `1.0` 两根基准水平线忽略用户 `lineStyle` 与 `thickness`，恒定以 `1pt` 线宽 + 小点虚线（`.dash2` = `[2, 3]`，沿用 `drawing.colorToken`）绘制；中间 5 档（`0.191 / 0.382 / 0.5 / 0.618 / 0.809`）遵循用户所选 `lineStyle` 与 `thickness`。
   - 仅在 `isSelected == true` 时（黄金率对 D108 的显式具名例外，含拖动节点期间），在第一锚 `p1` 与第二锚 `p2` 之间绘制同款固定 `1pt` + `[2, 3]` 小点虚线引导线，帮助指明节点拖动方向与锚点位置；不参与 `hitTest`，取消选中即隐藏。
2. **两列标注顺序对调 + 黄金率隐藏 `0`/`1.0` 标注**：
   - 黄金率与波浪尺共用 `DrawingRatioLabelLayout` 对调两列：改为 **股价离线更近（内侧）、比例数值离线更远（外侧）**，仍各自列内右对齐 + 等宽数字。
   - 黄金率开启左/右标注时过滤 `0` 与 `1.0` 两档，仅显示 `0.191 / 0.382 / 0.5 / 0.618 / 0.809` 共 5 档；波浪尺保持 9 档完整显示。
3. **画完即调节点 + 连续画线（2A = 方案 A）**：
   - 放宽 `DrawingEditRouter.nodeDragPreconditions`：处于 `.draw` 模式、无未完成落锚（`pendingAnchors.isEmpty && !isPolylineDraftActive`）且当前存在自动选中线条时，允许直接按住选中线的黑点节点拖动调整；轻点空白仍正常落新锚连续画线。
   - `ChartContainerView.handleDrawingTap` 在 `.draw` 分支同步增加 `guard !DrawingEditRouter.nodeDragInFlight(engine: engine)`，防止拖动节点期间误落新锚。
   - 拖动节点期间无论 `.draw`/`.select` 态，渲染层 `◎` 同心圆始终跟随 `nodeDragOwner.anchorIndex`；`.draw` 态松手后由 `drawModeFocusedNodeIndex` 保留在该节点而不弹回末锚。
4. **按工具记忆本局最后样式（3A = 选项 1）**：
   - `DrawingSession` 在会话内按 `DrawingToolType` 记忆每种划线工具最后选择的 5 项样式（`stylesByTool`，无参数/切走再切回、甚至开关画线模式后仍自动恢复），保持 `defaultStyle` 为当前工具活跃态真值与 `fallbackDefaultStyle` 作未访问工具/续训基线，并让 `DrawingDefaultStyleDelta` 按工具粒度隔离撤销恢复；不修改数据库 schema 与 `TrainingSessionCoordinator`（严格避开轨道 D 隔离禁区）。

---

## 5. L2 独立 Spec Review 记录（`review-routing` V1.7.1）

```text
Review: Spec Review / docs/superpowers/specs/2026-12-02-drawing-tools-P2a-golden-wave-design.md
Tier: L2
Reviewer requested: omp / opencode-go / glm-5.3 / high (repository_read_only, tools: read,grep,glob)
Runtime observed: exit=0, provider=opencode-go, model=glm-5.3, stopReason=stop, effort=not independently observable, tools_used=[read, grep, glob], errors=none
Reason: W3 必需 Spec Review 门；涵盖 projected(for:) 跨工具回落泛化、GoldenRatioTool/WaveRulerTool 双形态几何、共用两列对齐标注排版、7 工具类型行布局与 19 项测试/守卫同步清单
Outcome: PASS（第 1 轮 CHANGES_REQUIRED：1 Major `rowH` 未定义 + 3 Minor + 3 Suggestion；第 2 轮 PASS，R1 全部阻塞与非阻塞项闭环，仅 1 条非阻塞 Minor 措辞润色并在回填 §5 时一并修净）
Rounds: 2 / 3 / 6
Failed invocations: 0
Fallback / escalation: none
Budget extensions: none
Unresolved blockers: none
```
