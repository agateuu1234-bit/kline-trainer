# P1c Slice 5：通道线 `ChannelTool` + 箱体 `RectTool` Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 在 P1c-4 建立的多锚落点与样式泛化地基之上，在独立分支 `drawing/p1c-5-channel-rect` 交付 3 锚 `ChannelTool`（直线/射线/线段 + 平行线 + 填充带）与 2 锚 `RectTool`（对角归一化 + 极淡填充 + 无线型子类），完成四处登记与 `DrawingTypeOverlay` 第 3/4 个图标接线，并补齐 P1c-5-N1–N9、Q6/Q14/Q21、节点拖动、§8 三组举证与三绿门验证。

**Architecture:** 在无 UIKit 依赖的 CoreGraphics 层新增 `ChannelTool` 与 `RectTool`（`render` / `hitTest` / `isVisible` 严格共用同一 `visibleGeometry`，遵循 D131，Sutherland-Hodgman 裁剪通道带至 `mainChartFrame`）；Q6 填充在现有 `KLineView.drawDrawings` 单趟内先 fill 后 stroke，零 `DrawingTool` 协议变更。在 `DrawingToolRegistry`、`DrawingToolType.implemented`、`DrawingStyleAvailability.styleRules` 与 `DrawingNodeGeometry.toolsWithNodes` 四处同步扩展 `[.horizontal, .trend, .channel, .rect]`，`DrawingTypeOverlay` 接入通道线与箱体图标，既有「用 `.channel`/`.rect` 充当未实现桩」的测试统一改用 `.polyline`。

**Tech Stack:** Swift 6 (`swift-testing` / XCTest)、CoreGraphics、SwiftUI/UIKit（`#if canImport(UIKit)` + Mac Catalyst 门）、SQLite (`KlineTrainerPersistence`)。

**Spec / Requirements Basis (W2 — Standard):**
- 上游母 spec：[`docs/superpowers/specs/2026-07-04-drawing-tools-expansion-design.md`](../specs/2026-07-04-drawing-tools-expansion-design.md)（§3.1、§5.3、§5.11）
- P1c 拆分 spec：[`docs/superpowers/specs/2026-08-25-drawing-tools-P1c-split-addendum.md`](../specs/2026-08-25-drawing-tools-P1c-split-addendum.md)（§6 第 5 片、§8 三组举证、D106–D111）
- P1c-4 spec：[`docs/superpowers/specs/2026-11-27-drawing-tools-P1c-4-trendline-design.md`](../specs/2026-11-27-drawing-tools-P1c-4-trendline-design.md)（§7.1 Catalyst 基线规则、§7.2 #1/#2/#4 交接）
- **Plan Review 记录（`review-routing` V1.7.1）**：
  - `Review: Plan Review / docs/superpowers/plans/2026-12-01-drawing-p1c-5-channel-rect.md`
  - `Tier: L2`
  - `Reviewer requested: omp / opencode-go / glm-5.3 / high`
  - `Runtime observed: provider=opencode-go, model=glm-5.3, stopReason=stop, effort=not independently observable`
  - `Reason: W2 必需 Plan Review 门；涉及多模块几何与既有守卫翻新`
  - `Outcome: PASS（0 Critical/Major，3 Minor 卫生建议已合入下方任务注释）`
  - `Rounds: 1 / 3 / 6`
  - `Failed invocations: 0`
  - `Fallback / escalation: none`
  - `Budget extensions: none`
  - `Unresolved blockers: none`
- 用户拍板设计决议（2026-12-01，全部按方案 A 锁定）：
  1. **Q6（填充层级与不透明度）**：保持单趟 `drawDrawings` 层级（K 线/MA66/BOLL 之上、标记/轴标签/节点/光标之下），先 fill 后 stroke 且 `clip(to: mainChartFrame)`；填充色取 `DrawingColorResolver.resolve(drawing.colorToken, scheme: scheme)`；`ChannelTool` 日间 alpha `0.10` / 夜间 `0.14`，`RectTool` 日间 alpha `0.07` / 夜间 `0.10`。
  2. **通道线几何**：`.segment` 对非垂直主线（`dx != 0`）按竖直平移 `Δy = p3.y - y_main(p3.x)`（垂直主线 `dx == 0` 按水平平移 `Δx = p3.x - p1.x`），当 `p3` 落在 `[p1, p2]` 跨度外时将第二线扩展至刚好覆盖 `p3`；`.ray` 过 `p3` 的平行线沿主线单位方向 `u = normalize(p2 - p1)` 的反方向 `-u` 后延固定 `24pt`（正向射线即向左延 `24pt`）再沿 `+u` 延至边界。
  3. **退化几何边界**：`ChannelTool` 当 `p1 == p2` 时 fail-closed 返回 `nil`，三点共线（垂直距 `< 1e-6`）保持可见（双线重合、空 `fillPolygon`、跳过填充、线上可命中）；`RectTool` 四象限对角归一化为非负矩形，`width <= 0 || height <= 0`（含重合点与零宽/零高 1D 退化）fail-closed 返回 `nil`，仅描裁剪进 `mainChartFrame` 的真实边框（不画视口假边框）。
  4. **类型行图标**：`.channel` 用轻量 `Canvas` 绘制两条平行斜线（`.accessibilityLabel("通道线")`）；`.rect` 用 SF Symbol `"rectangle"`（`.accessibilityLabel("箱体")`）。

## Global Constraints

- **禁止修改路径**：`backend/**`、`docs/runbooks/**`、`ios/KlineTrainer/KlineTrainer/KlineTrainerApp.swift`、`AppConfig.swift`、`DefaultTrainingSetReader.swift`、`DefaultZipExtractor.swift`。
- **明确不做 P1c-6**：不做 `PolylineTool`、不定锚数、底栏临时 4 键、锚点级撤销栈、节点选中态、删单节点；不做 P2–P6。
- **契约与迁移不变**：`CONTRACT_VERSION` 维持 `"1.15"`，`PRAGMA user_version` 维持 `8`，零 DB 迁移。
- **D131 / D108 / D150**：`render` / `hitTest` / `isVisible` 严格共用同一纯函数几何判据；`render` 忽略 `isSelected`（不因选中变蓝）；`DrawingLabelLayout.labelContent` 保持 `.horizontal` 专属，`.channel` 与 `.rect` 恒返回 `nil`。
- **G5 / G5b**：全 `Sources/` 中 `1...5` 字面量仅存于 `DrawingEnums.swift`；`ChannelTool` 与 `RectTool` 均复用 `HorizontalLineTool.lineWidth(forThickness:)` 与 `HorizontalLineTool.dashPattern(for:)`。
- **D120 / T2b / Q14**：`isRenderableSubType(` 仅出现在既有 4 文件且 `UI/` 零命中；`RectTool` 必须在 `styleRules` 中设置 `renderableLineSubType: { _ in true }` + `uiLineSubTypeEnabled: { _ in false }` + `labelModeEnabled: { _, _ in false }`。
- **四集等价不变量**：`DrawingToolType.implemented == Set(DrawingToolRegistry.tools.keys) == DrawingStyleAvailability.toolsWithStyleMatrix == DrawingNodeGeometry.toolsWithNodes == [.horizontal, .trend, .channel, .rect]`。
- **`DrawingTypeOverlay` 守卫**：禁止出现 `activeDrawingTool` 标识符；保持 `let isLit = isDrawMode && activeTool == t`、`.stroke(isLit ? Color.accentColor : Color.secondary.opacity(0.35), lineWidth: 1.5)`、`.foregroundStyle(isLit ? Color.accentColor : Color.secondary)` 及三态 `.accessibilityValue` 不变。
- **Catalyst 基线同步**：新增 UIKit-gated 测试或总用例数变化超 `±30` 时，必须用 `python3 .github/scripts/uikit-expected-tests.py` 更新 `.github/scripts/catalyst-uikit-baseline.txt`，并同步 `catalyst-total-baseline.txt`、`fixtures/pass-main-current.log`、`fixtures/all-passed.tests.json` 与 `catalyst-gate.test.sh`。

## Review Focus

1. **凸多边形填充带与视口边界裁剪（`ChannelTool`）**：当通道一侧平行线（或主线）滑出 `mainChartFrame`，而另一侧线或两线之间的带状区域仍穿过主图时，`fillPolygon` 必须由两条未裁剪通道边缘构成的凸四边形经 Sutherland-Hodgman 裁剪至 `mainChartFrame` 得出，避免仅因一边出界就整条失踪或把端点夹回框内破坏斜率/填充带命中。
2. **通道线 `.segment` 平行线扩展、`.ray` 方向与共线退化（`ChannelTool`）**：当 `p3` 投影参数 `tP3` 落在 `[0, 1]` 之外（如 `tP3 < 0` 或 `tP3 > 1`），平行线必须扩展至覆盖 `[min(0, tP3), max(1, tP3)]` 才同时过 `p3` 与对齐主线；`.ray` 在反向（`p2.x < p1.x`）与纯垂直（`dx == 0`）下必须对称沿 `-u` 后延 `24pt`；三点共线时 `fillPolygon` 为空且线上仍可命中（防止拖 `p3` 跨线翻转方向时出现空洞）。
3. **箱体大矩形覆盖视口与真实边框裁剪（`RectTool`）**：当箱体四周均在 `mainChartFrame` 外（`rawRect` 完全包住视口）时，`clippedFillRect == mainChartFrame` 且 `visibleEdges` 为空——此时 `isVisible` 仍须为 `true`、内部填充仍须渲染且内部 `hitTest == true`；而当箱体仅部分跨出视口时，超出边框不得被夹到视口边缘画成「假边框」。
4. **箱体 Q14 双半与默认样式保护（`DrawingStyleAvailability` + `DrawingEditRouter`）**：`.rect` 在 `.straight` / `.ray` / `.segment` 下 `isRenderableSubType == true` 且全部可落线/选中/改色改粗细改虚线/加解锁/删除；同时面板 `uiLineSubTypeEnabled` 3 档全 `false`、`uiLabelModeEnabled` 12 格全 `false`，且 `hasAnyEnabledLabelMode(.rect) == false`，修改 `.rect` 样式后切回 `.trend`/`.horizontal` 不污染 `defaultStyle` 中的规范 `lineSubType` 与 `labelMode`。
5. **同周期不变量测试有效性（`TrainingEngineInteractionTests.engineMultiPeriod()`）**：P1c-5-N8 必须使用 `engineMultiPeriod()` + `.toSmaller` 验证切周期前有 `pendingAnchors` 且切换后 `upperPanel.period` 真实变化（禁止 `TrainingEngine.preview()` 撞 no-op 假绿）；持久化 N8 必须覆盖 `finalize` / `pending_training` / `pending_replay` / `review` 并逐锚校验 `period / candleIndex / price`。

---

### Task 1：`ChannelTool` 与 `RectTool` 纯几何、渲染与命中实现（TDD）

**Files:**
- Create: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/ChannelTool.swift`
- Create: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/RectTool.swift`
- Create: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/ChannelToolTests.swift`
- Create: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/RectToolTests.swift`

**Interfaces:**
- Consumes: `DrawingTool`, `TrendLineTool.clipSegmentPoints(p1:p2:subType:frame:)`, `HorizontalLineTool.lineWidth(forThickness:)`, `HorizontalLineTool.dashPattern(for:)`, `DrawingColorResolver.resolve(_:scheme:)`, `CoordinateMapper`.
- Produces:
  - `@MainActor public struct ChannelTool: DrawingTool`（`type == .channel`, `requiredAnchors == 3...3`, `nonisolated static func fillOpacity(for scheme: AppColorScheme) -> CGFloat`, `nonisolated static func visibleGeometry(for drawing: DrawingObject, mapper: CoordinateMapper) -> VisibleGeometry?`）
  - `@MainActor public struct RectTool: DrawingTool`（`type == .rect`, `requiredAnchors == 2...2`, `nonisolated static func fillOpacity(for scheme: AppColorScheme) -> CGFloat`, `nonisolated static func visibleGeometry(for drawing: DrawingObject, mapper: CoordinateMapper) -> VisibleGeometry?`）

- [ ] **Step 1: 编写失败单测 `ChannelToolTests.swift` 与 `RectToolTests.swift`**

在 `ChannelToolTests.swift` 覆盖：
- **P1c-5-N3（平行线同斜率且过 `p3`）**：验证 `.segment` 下 `mainLine` 连 `p1-p2`、`parallelLine` 与 `mainLine` 斜率相等且点 `p3` 到 `parallelLine` 直线距离 `< 1e-6`；额外覆盖 `p3` 落在 `[p1, p2]` 投影之外时 `parallelLine` 延展至包含 `p3`；垂直主线（`dx == 0`）水平平移过 `p3`。
- **P1c-5-N4（射线过 `p3` 左延 24pt 且共线）**：验证正向 `.ray`（`p2.x > p1.x`）时 `parallelLine.start` 在 `p3.x` 左侧、距 `p3` 恰好 `24pt`（未裁情况下）且严格共线在过 `p3` 与主线平行的直线上；反向 `.ray`（`p2.x < p1.x`）与垂直 `.ray` 对称沿 `-u` 后延 `24pt`；`.straight` 两线均无限延至 `mainChartFrame` 边界。
- **P1c-5-N5（填充带内命中 + 带外不命中 + 单边出屏裁剪）**：落在两线中间空白处 `hitTest == true`；带外点（主线外侧 20pt、平行线外侧 20pt、`.segment` 两端之外）`hitTest == false`；主线在框外而 `parallelLine` 或填充带穿过视口时，`isVisible == true` 且带内 `hitTest == true`。
- **退化与边界**：`p1 == p2` → `visibleGeometry == nil` & `hitTest == false`；三点共线 → `visibleGeometry != nil`、`fillPolygon.isEmpty`、线上 `hitTest == true`、带外 `false`；`anchors.count < 3` / `subtractingReportingOverflow` 溢出 / `NaN` 价位 / 空 `mainChartFrame` → `nil`；Q6 `fillOpacity(.light) == 0.10`、`fillOpacity(.dark) == 0.14`。

在 `RectToolTests.swift` 覆盖：
- **P1c-5-N6（4 种对角组合无负宽高）**：左上→右下、右下→左上、左下→右上、右上→左下四组 `rawRect` 均为正宽高矩形（`width > 0, height > 0`），且四组规格相等。
- **P1c-5-N7（内部命中 + 外部不命中 + 边框 8pt 容差）**：矩形内部中心点 `hitTest == true`；外部距边框 `> 8pt` 点 `hitTest == false`；外部距边框 `<= 8pt` 点 `hitTest == true`。
- **视口裁剪边界（Review Focus #3）**：部分出屏时仅包含落在 `mainChartFrame` 内的真实边框（不在视口边缘伪造新边框）；`rawRect` 完全包住 `mainChartFrame` 时 `visibleEdges.isEmpty` 但 `clippedFillRect == mainChartFrame`、`isVisible == true`、`hitTest == true`。
- **退化与线型无关性**：`p1 == p2`、同 K 线零宽（`width == 0`）、同价零高（`height == 0`）、`anchors.count < 2`、整数溢出、`NaN` 均 fail-closed 返回 `nil`；`.straight` / `.ray` / `.segment` 三种 `lineSubType` 产出完全相同的 `visibleGeometry`；Q6 `fillOpacity(.light) == 0.07`、`fillOpacity(.dark) == 0.10`。

- [ ] **Step 2: 运行定向 `swift test` 验证编译/测试失败（红灯）**

Run: `TMPDIR=/tmp CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache swift test --disable-sandbox --package-path ios/Contracts --filter "ChannelToolTests|RectToolTests"`
Expected: FAIL（`ChannelTool` 与 `RectTool` 尚未定义）。

- [ ] **Step 3: 实现 `ChannelTool.swift` 与 `RectTool.swift`**

1. `ChannelTool.swift`（仅 `import CoreGraphics`）：
   - `static var type: DrawingToolType { .channel }`，`var requiredAnchors: ClosedRange<Int> { 3...3 }`，`hitTolerance: CGFloat = 8`，`rayParallelBackExtension: CGFloat = 24`。
   - `VisibleGeometry` 包含 `mainLine: (start: CGPoint, end: CGPoint)?`、`parallelLine: (start: CGPoint, end: CGPoint)?`、`fillPolygon: [CGPoint]`。
   - `visibleGeometry(for:mapper:)`：
     - 校验 `anchors.count >= 3`、三锚点对 `mapper.viewport.startIndex` 均不发生 `subtractingReportingOverflow`、映射后 `p1, p2, p3` 六个坐标均有限、`frame = mapper.viewport.mainChartFrame` 宽高 `> 0`、`dx != 0 || dy != 0`。
     - 计算主线偏移到 `p3` 的平移向量：当 `dx != 0` 时垂直平移 `(0, p3.y - (p1.y + ((p3.x - p1.x) / dx) * dy))`；当 `dx == 0` 时水平平移 `(p3.x - p1.x, 0)`。记主线参数向量 `d = (dx, dy)`，单位向量 `u = d / len`，`p3` 在平行线上的参数 `tP3 = ((p3 - qBase) · d) / len²`。
     - 按 `drawing.lineSubType` 计算两线参数区间与未裁剪四边形顶点，再经 `TrendLineTool.clipSegmentPoints` 裁剪 `mainLine` / `parallelLine`，并当垂直距 `>= 1e-6` 时经 Sutherland-Hodgman 裁剪凸四边形（`.straight` 使用足够包围 `frame` 对角线跨度的有界大区间）得到 `fillPolygon`（少于 3 顶点清空）。若 `mainLine == nil && parallelLine == nil && fillPolygon.isEmpty` 则返回 `nil`。
   - `render`：保存状态 → `clip(to: frame)` → 若 `fillPolygon.count >= 3` 用 `DrawingColorResolver.resolve` 叠 `fillOpacity(for: scheme)` 填充 → 用不透明线色 + `HorizontalLineTool.lineWidth` + `HorizontalLineTool.dashPattern` 描边可见线段（忽略 `isSelected`）。
   - `hitTest`：命中 `mainLine` / `parallelLine`（垂距 `<= 8pt`）或 `pointInConvexPolygon(point, polygon: fillPolygon)`（支持顺/逆时针）。
   - `isVisible`：`visibleGeometry(for: drawing, mapper: mapper) != nil`。
2. `RectTool.swift`（仅 `import CoreGraphics`）：
   - `static var type: DrawingToolType { .rect }`，`var requiredAnchors: ClosedRange<Int> { 2...2 }`，`hitTolerance: CGFloat = 8`。
   - `visibleGeometry(for:mapper:)`：校验 `anchors.count >= 2`、两锚溢出/有限性、`frame` 非空；规范化 `rawRect` 并校验 `rawRect.width > 0 && rawRect.height > 0`；求 `clippedFillRect = rawRect.intersection(frame)`，若 `clippedFillRect.isNull || clippedFillRect.isEmpty` 返回 `nil`；分别用 `TrendLineTool.clipSegmentPoints(..., subType: .segment, frame: frame)` 裁剪四条真实边形成 `visibleEdges`（忽略 `lineSubType`）。
   - `render`：保存状态 → `clip(to: frame)` → 填充 `clippedFillRect`（`fillOpacity(for: scheme)`）→ 描边 `visibleEdges`（复用 `HorizontalLineTool.lineWidth` / `dashPattern`，忽略 `isSelected`）。
   - `hitTest`：`clippedFillRect.contains(point)` 或对任一 `visibleEdges` 垂距 `<= 8pt`。
   - `isVisible`：`visibleGeometry(for: drawing, mapper: mapper) != nil`。

- [ ] **Step 4: 运行定向 `swift test` 验证转绿**

Run: `TMPDIR=/tmp CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache swift test --disable-sandbox --package-path ios/Contracts --filter "ChannelToolTests|RectToolTests"`
Expected: PASS（0 failures）。

- [ ] **Step 5: 提交 Task 1**

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/Drawing/ChannelTool.swift \
  ios/Contracts/Sources/KlineTrainerContracts/Drawing/RectTool.swift \
  ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/ChannelToolTests.swift \
  ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/RectToolTests.swift
git commit -m "feat(drawing): add ChannelTool and RectTool pure geometry, render and hitTest"
```

---

### Task 2：四处登记扩展、`DrawingTypeOverlay` 第 3/4 图标与既有测试迁移

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingToolRegistry.swift:10-13`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Models/Models.swift:44-47`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingStyleAvailability.swift:1-90`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingNodeGeometry.swift:29-34`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/DrawingTypeOverlay.swift:1-54`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingToolTypeCaseIterableTests.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingUndoStackTests.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingToolStyleMatrixTests.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingObjectStyleEditTests.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingNodeGeometryTests.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingDefaultStyleSanitizeTests.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingEditDurabilityGateTests.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingEditRouterTests.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/NodeDragPreconditionsTests.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/UpdateDrawingAnchorTests.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DefaultDrawingInputControllerTests.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/TrendLineEditRouterTests.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingLabelLayoutTests.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/TrainingEngineDrawingSessionTests.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Render/KLineViewCompileTests.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Render/ChartContainerViewDrawingSessionTests.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Render/DrawingTapHitShieldTests.swift`

**Interfaces:**
- Consumes: `ChannelTool`、`RectTool`。
- Produces:
  - `DrawingToolRegistry.tools` 含 `.horizontal, .trend, .channel, .rect`
  - `DrawingToolType.implemented == [.horizontal, .trend, .channel, .rect]`
  - `DrawingStyleAvailability.styleRules` 含 `.channel` 与 `.rect`（`.rect` 遵循 Q14：`renderableLineSubType: { _ in true }`, `uiLineSubTypeEnabled: { _ in false }`, `labelModeEnabled: { _, _ in false }`）
  - `DrawingNodeGeometry.toolsWithNodes == [.horizontal, .trend, .channel, .rect]`
  - `DrawingTypeOverlay` 展示 `[.horizontal, .trend, .channel, .rect]` 四个按钮及无障碍标签 `"水平线"` / `"趋势线"` / `"通道线"` / `"箱体"`

- [ ] **Step 1: 同步更新既有测试/守卫中的四集断言与未实现桩（`.channel`/`.rect` → `.polyline`）**

1. 将以下测试中把 `.channel`（或 `.rect`）用作「未实现工具 / 表外工具」的桩全部替换为 `.polyline`（按符号精准修改，**不改动** `PanelShield.rect(...)` 与通用持久化负载 `TrainingEngineDrawingCommitTests`）：
   - `DrawingUndoStackTests.swift`（`rejectedBeginKeepsStack`：同步更新 `:221` 前提断言 `!DrawingToolType.implemented.contains(.polyline)` 与 `:222` 参数 `.polyline`）
   - `DrawingObjectStyleEditTests.swift`
   - `DrawingNodeGeometryTests.swift` (`unregisteredToolHasNoNodes` 更新为 `.polyline`，`:30` 更新为 `[.horizontal, .trend, .channel, .rect]`)
   - `DrawingDefaultStyleSanitizeTests.swift`
   - `DrawingEditDurabilityGateTests.swift`
   - `DrawingEditRouterTests.swift`
   - `NodeDragPreconditionsTests.swift`
   - `UpdateDrawingAnchorTests.swift`
   - `DefaultDrawingInputControllerTests.swift`（`shouldCommit` 校验 `.channel` 2 锚 `false` / 3 锚 `true`、`.rect` 1 锚 `false` / 2 锚 `true`、未实现 `.polyline` 恒 `false`）
   - `TrendLineEditRouterTests.swift`（四集等价不变量更新为 `[.horizontal, .trend, .channel, .rect]`，`selectOrToggleTool` 未实现桩改 `.polyline`）
   - `TrainingEngineDrawingSessionTests.swift`
   - `ChartContainerViewDrawingSessionTests.swift`
2. 更新矩阵与枚举断言：
   - `DrawingToolTypeCaseIterableTests.swift`: `implemented == [.horizontal, .trend, .channel, .rect]`。
   - `DrawingToolStyleMatrixTests.swift`: 表内 4 工具、表外 9 工具（`9*3 == 27`、`9*12 == 108`），补充 `.channel`（线型全 `true`、标注全 `false`）与 `.rect`（`renderableLineSubType` 全 `true`、`uiLineSubTypeEnabled` 全 `false`、`labelModeEnabled` 12 格全 `false`、`hasAnyEnabledLabelMode(.rect) == false`）。
   - `DrawingLabelLayoutTests.swift`: 补充 `.channel` 与 `.rect` 在 `.left/.right/.show` 下 `labelContent == nil`（D150 / Q10）。
   - `KLineViewCompileTests.swift`: 断言 `.channel` 与 `.rect` 已在 `KLineView.drawingTools` 中，未实现 `.polyline` 为 `nil`。
   - `DrawingTapHitShieldTests.swift`: 追加 `.accessibilityLabel("通道线")` 与 `.accessibilityLabel("箱体")`（对应 `"通道线"` / `"箱体"`）。

- [ ] **Step 2: 运行受影响测试确认红灯**

Run: `TMPDIR=/tmp CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache swift test --disable-sandbox --package-path ios/Contracts --filter "DrawingToolTypeCaseIterableTests|DrawingToolStyleMatrixTests|DrawingNodeGeometryTests|DefaultDrawingInputControllerTests|TrendLineEditRouterTests|DrawingLabelLayoutTests"`
Expected: FAIL（四处登记尚未扩展）。

- [ ] **Step 3: 更新四处登记与 `DrawingTypeOverlay.swift`**

1. `DrawingToolRegistry.swift`: 加入 `.channel: ChannelTool()`, `.rect: RectTool()`。
2. `Models.swift`: `static let implemented: Set<DrawingToolType> = [.horizontal, .trend, .channel, .rect]`。
3. `DrawingStyleAvailability.swift`: 在 `styleRules` 加入 `.channel`（`renderable: { _ in true }`, `ui: { _ in true }`, `label: { _, _ in false }`）和 `.rect`（`renderable: { _ in true }`, `ui: { _ in false }`, `label: { _, _ in false }`），更新过时注释提及未注册示例为 `.polyline`。
4. `DrawingNodeGeometry.swift`: `toolsWithNodes = [.horizontal, .trend, .channel, .rect]`。
5. `DrawingTypeOverlay.swift`: `ForEach([DrawingToolType.horizontal, .trend, .channel, .rect], id: \.self)`，保留 `isLit` / `.stroke` / `.foregroundStyle` / 三态 `.accessibilityValue`；新增辅助视图/方法为 `.channel` 渲染 `Canvas` 两条平行斜线（`16x16`），`.rect` 渲染 `Image(systemName: "rectangle")`，各自 `.accessibilityLabel` 为 `"水平线"` / `"趋势线"` / `"通道线"` / `"箱体"`，绝不出现 `activeDrawingTool`。

- [ ] **Step 4: 运行全部 host `swift test` 验证转绿**

Run: `TMPDIR=/tmp CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache swift test --disable-sandbox --package-path ios/Contracts`
Expected: PASS（0 failures）。

- [ ] **Step 5: 提交 Task 2**

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/Drawing/ \
  ios/Contracts/Sources/KlineTrainerContracts/Models/Models.swift \
  ios/Contracts/Sources/KlineTrainerContracts/UI/DrawingTypeOverlay.swift \
  ios/Contracts/Tests/
git commit -m "feat(drawing): register ChannelTool and RectTool across registry, style rules, nodes and type overlay"
```

---

### Task 3：集成路由（N1/N2/N8/N9/Q14/Q21/拖动）、§8 三路径持久化与 UIKit 渲染测试

**Files:**
- Create: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/ChannelRectEditRouterTests.swift`
- Create: `ios/Contracts/Tests/KlineTrainerPersistenceTests/ChannelRectPersistenceRoundtripTests.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawDrawingsDispatchTests.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Render/ChartContainerViewDrawingSessionTests.swift`

**Interfaces:**
- Consumes: `ChannelTool`、`RectTool`、`DrawingPendingGeometry`、`DrawingEditRouter`、`DrawingNodeGeometry`、`DrawingNodeDrag`、`TrainingEngine`、`DefaultAppDB`、`PendingTrainingRepositoryImpl`、`PendingReplayRepositoryImpl`。
- Produces: P1c-5-N1/N2/N8/N9、Q14 双半、Q21 节点投影与近邻歧义、3/2 锚拖动、§8 三组举证 channel/rect 分量、UIKit 渲染填充带像素验证与 `DrawingStyleParams` 实例化测试。

- [ ] **Step 1: 编写 `ChannelRectEditRouterTests.swift`、`ChannelRectPersistenceRoundtripTests.swift` 与 UIKit 测试**

1. `ChannelRectEditRouterTests.swift`：
   - **N1**：`.channel` 落第 1 锚 → `pendingAnchors.count == 1`, `segments.isEmpty`, `drawings.isEmpty`, `selectedDrawingID == nil`；落第 2 锚 → `pendingAnchors.count == 2`, `marks.count == 2`, `segments.count == 1`（主线）, `drawings.isEmpty`, `selectedDrawingID == nil`。
   - **N2**：`.channel` 落第 3 锚经 `DrawingEditRouter.commitPendingAndSelect` → `drawings.count == 1`, `anchors.count == 3`, `pendingAnchors.isEmpty`, `selectedDrawingID == drawings[0].id`。
   - **N8（§8 第 2 组同周期不变量）**：使用 `TrainingEngineInteractionTests.engineMultiPeriod()` + `.toSmaller`，分别测 `.channel`（1 锚 & 2 锚）和 `.rect`（1 锚）切周期后 `pendingAnchors.isEmpty`、`upperPanel.period` 确实由 `.m60` 切至 `.m15`、`drawingModeActive == true` 且 `activeDrawingTool` 保留。
   - **N9 & Q14 双半（箱体正常落线 + 线型全灰）**：
     - 半边 A：`defaultStyle.lineSubType` 分别设 `.straight` / `.ray` / `.segment` 下用 `.rect` 落 2 锚均成功落线、自动选中、可修改颜色/粗细/线样式、可加锁/解锁/删除，且修改 `.rect` 样式不覆盖规范 `defaultStyle.lineSubType` 或 `labelMode`；
     - 半边 B：`DrawingStyleAvailability.uiLineSubTypeEnabled(_, toolType: .rect)` 三档全 `false`、`uiLabelModeEnabled(_, _, toolType: .rect)` 12 格全 `false`。
   - **Q21 & T-Drag**：
     - `.channel` 3 锚 `DrawingNodeGeometry.marks` 坐标逐个等于 `indexToX`/`priceToY`；近邻两点距 4pt 时 `hitTestNode` 命中较近下标（等距取小）；分别拖动 `anchors[0]`、`anchors[1]`、`anchors[2]`（含将 `p3` 拖跨主线反向），验证仅目标锚更新、其余 2 锚原样保留、每次只入 1 条撤销记录，且拖 `0` 重合 `1` 时 `producesRealNode == false`。
     - `.rect` 2 锚 `marks` 坐标对齐与近邻命中；分别拖动对角节点 `0` 与 `1`，验证另一对角锚原样保留、入 1 条撤销记录，且拖到与另一锚同 K 线（零宽）或同价位（零高）时 `producesRealNode == false`。
2. `ChannelRectPersistenceRoundtripTests.swift`（**§8 第 1 组 & 第 3 组 ①**）：
   - 构造 3 锚 `.channel`（`.ray`）与 2 锚 `.rect`（`.segment`），分别走 `finalize`（`insertRecord` / `loadRecordBundle`）、`pending`（`pending_training` & `pending_replay`）、`review`（`appendReviewDrawing` + `saveWorking` + `commitSaved` + `loadArchive`），逐锚断言 `anchors.count` 及每个锚的 `period`、`candleIndex`、`price`、样式字段无损往返。
3. UIKit-gated 测试（`DrawDrawingsDispatchTests.swift` & `ChartContainerViewDrawingSessionTests.swift`）：
   - `DrawDrawingsDispatchTests.swift` 新增：① `ChannelTool` 亮/暗配色渲染出填充带内部非透明低 alpha 像素与两条边界高 alpha 像素，且超 `mainChartFrame` 零泄漏；② `RectTool` 渲染出内部低 alpha 填充像素与边框高 alpha 像素，且四边均在 `mainChartFrame` 裁剪内；③ 实例化 `DrawingTypeOverlay(activeTool: .channel, ...)` 与 `DrawingStyleParams(..., toolType: .rect, ...)` 编译与值语义校验（注意：新增 `#if canImport(UIKit)` `@Test` 显示名不得重复，并在 Task 4 同步基线）。
   - `ChartContainerViewDrawingSessionTests.swift` 新增端到端测试：通过 `handleDrawingTapForTesting` 连点 3 下完成 `.channel` 提交与选中、连点 2 下完成 `.rect` 提交与选中。

- [ ] **Step 2: 运行测试验证通过（或补齐细节）**

Run: `TMPDIR=/tmp CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache swift test --disable-sandbox --package-path ios/Contracts --filter "ChannelRectEditRouterTests|ChannelRectPersistenceRoundtripTests"`
Expected: PASS（0 failures）。

- [ ] **Step 3: 运行全部 host `swift test` 验证无回归**

Run: `TMPDIR=/tmp CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache swift test --disable-sandbox --package-path ios/Contracts`
Expected: PASS（0 failures）。

- [ ] **Step 4: 提交 Task 3**

```bash
git add ios/Contracts/Tests/
git commit -m "test(drawing): add P1c-5 edit router, node drag, persistence roundtrip and UIKit render tests"
```

---

### Task 4：三项 iOS 验证门与 Catalyst 基线同步

**Files:**
- Modify: `.github/scripts/catalyst-uikit-baseline.txt`（由 `uikit-expected-tests.py` 重新生成）
- Modify: `.github/scripts/catalyst-total-baseline.txt`（本片新增 4 个测试文件 + 多条 UIKit 测试，预期增量超 `±30`，必同步）
- Modify: `.github/scripts/fixtures/pass-main-current.log`
- Modify: `.github/scripts/fixtures/all-passed.tests.json`
- Modify: `.github/scripts/catalyst-gate.test.sh`

- [ ] **Step 1: 运行 host `swift test` 确认全绿且无编译器 `error:`**

Run: `TMPDIR=/tmp CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache swift test --disable-sandbox --package-path ios/Contracts`
Expected: PASS（0 failures）。

- [ ] **Step 2: 运行 Mac Catalyst 冷构建测试并按需同步基线**

1. 清理旧 `/tmp/catalyst.xcresult`，创建临时 derivedDataPath：
```bash
rm -rf /tmp/catalyst.xcresult
CATALYST_DD=$(mktemp -d)
cd ios/Contracts && xcodebuild test \
  -scheme KlineTrainerContracts-Package \
  -destination 'platform=macOS,variant=Mac Catalyst' \
  -only-testing:KlineTrainerContractsTests \
  -derivedDataPath "$CATALYST_DD" \
  -resultBundlePath /tmp/catalyst.xcresult 2>&1 | tee /tmp/catalyst-p1c5.log
```
2. 用 `python3 .github/scripts/uikit-expected-tests.py > .github/scripts/catalyst-uikit-baseline.txt` 同步 UIKit-gated 基线清单。
3. 若总用例数相对 `2061` 超过 `±30` 或 `catalyst-gate.sh` 要求同步：更新 `.github/scripts/catalyst-total-baseline.txt`、`fixtures/pass-main-current.log`、`fixtures/all-passed.tests.json` 与 `catalyst-gate.test.sh`（参照 `git show 761b99ab -- .github/scripts/` 的结构）。
4. 运行闸门与闸门自测：
```bash
bash .github/scripts/catalyst-gate.sh /tmp/catalyst-p1c5.log
bash .github/scripts/catalyst-gate.test.sh
```
Expected: 两者均 exit 0，输出 `GATE PASS` 与全部 `ok`。

- [ ] **Step 3: 运行 iOS app build-for-running 验证**

```bash
APP_DD=$(mktemp -d)
xcodebuild build \
  -project ios/KlineTrainer/KlineTrainer.xcodeproj \
  -scheme KlineTrainer \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath "$APP_DD" \
  CODE_SIGNING_ALLOWED=NO 2>&1 | tee /tmp/app-build-p1c5.log
grep -F "** BUILD SUCCEEDED **" /tmp/app-build-p1c5.log
```
Expected: exit 0，存在 `** BUILD SUCCEEDED **`，零 `error:`。

- [ ] **Step 4: 检查并行隔离禁区与 `Sources/` 零警告，并提交基线同步**

1. 验证 `git diff --name-only origin/main` 不含任何禁止路径（`backend/**`, `docs/runbooks/**`, `KlineTrainerApp.swift`, `AppConfig.swift`, `DefaultTrainingSetReader.swift`, `DefaultZipExtractor.swift`）。
2. 提交 `.github/scripts/` 同步文件（如有）。

---

### Task 5：L2 Pre-PR Review（`review-routing`）与创建 PR

- [ ] **Step 1: 执行 L2 独立全分支 Pre-PR 评审（`origin/main..HEAD`）**
- 使用 OMP read-only 模式（`--no-tools --tools read,grep,glob`，临时 `runtime_overlay` YAML），候选顺序 `[go_glm53, codex_sol_medium, kimi_k31_pro_high]`，附上完整 diff 范围与三项验证实测输出。
- 若出现 Critical/Major 阻塞项，修复后重跑受影响验证门并复用同一评审者复审，直至 PASS。
- [ ] **Step 2: 推送分支 `drawing/p1c-5-channel-rect` 并开立对 `main` 的 PR**
- PR 描述附带 `review-routing` 最终 PASS 记录（含 reviewed commit SHA）与三项验证汇总。
