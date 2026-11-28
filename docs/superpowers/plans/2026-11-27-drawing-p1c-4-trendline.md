# P1c Slice 4：多锚落点泛化 + 趋势线 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 泛化多锚点落线、D106 画制中间态与跨平台工具注册表，交付 `TrendLineTool`（直线 / 射线 / 线段）、工具中立默认值与消费投影、`DrawingStyleParams` tool-aware 化、双图标 `DrawingTypeOverlay` 及全量单测/守卫/三绿门验收。

**Architecture:** 在无 UIKit 依赖的 CoreGraphics 层新增 `DrawingToolRegistry` 与 `TrendLineTool`（Liang-Barsky 裁剪）和 `DrawingPendingGeometry`（`.segment`-only 中间态投影）；`DrawingDefaultStyle.sanitized()` 解耦持久化解码与按工具投影，`DrawingStyleAvailability` 新增 `uiLineSubTypeEnabled` / `hasAnyEnabledLabelMode`；`DrawingEditRouter`、`DefaultDrawingInputController`、`RenderStateBuilder`、`KLineView`、`ChartContainerView` 与 `DrawingStylePanel`/`DrawingTypeOverlay` 统一消费注册表与 `panelToolType`。

**Tech Stack:** Swift 6 (`swift-testing` / XCTest)、CoreGraphics、SwiftUI/UIKit（`#if canImport(UIKit)` 条件编译 + Mac Catalyst 测试门）、SQLite (`KlineTrainerPersistence`)。

**Spec:** [`docs/superpowers/specs/2026-11-27-drawing-tools-P1c-4-trendline-design.md`](../specs/2026-11-27-drawing-tools-P1c-4-trendline-design.md)
- **Gate 1 / D147 对齐记录**：Kimi R1（`e6252232`）指出 2 处 `[low]` → 修于 `2d4dae58`；Antigravity Claude Opus 5.5 部分审阅（429 前）指出 2 处 §4 漏项 → 修于 `5db54abc`；Kimi R2 核实 F1–F15 与基线并指出 D151 无障碍态误报 `[low]` → 修于 `4aebfddc`；Kimi R3 确认零 high/medium 且建议 D147 明确中间态 `.segment` 语义 → 修于 `71292988`；D147 `KLineRenderState.pendingStyle` 对齐提交随 Gate 2 `--base 4aebfddc` 一并经 Kimi 复核。

## Global Constraints

- 严守 `DrawingSessionSourceGuardTests`：`DrawingSession.swift` 禁止出现任何 `public func`（所有变更方法保持 `internal`）；`ChartContainerView.swift` 在 `guard bounds.width > 0` 之前读取 `pendingAnchors`、`pendingAnchorPanel`、`defaultStyle`、`activeDrawingTool` 与 `mode`。
- 严守 `DrawingObjectStyleEditTests` N5：`DrawingStyleAvailability.swift` 保留 `horizontalLineSubTypeEnabled(`（1 处）、`horizontalLabelModeEnabled(`（1 处）及两版 `normalizedLabelMode(` 定义（共 2 处），仅停止由 `UI/` 调用横线专用函数。
- 严守 `DrawingStylePanelSourceGuardTests` G5 / G5b：全 `Sources/` 中 `1...5` 字面量仅存在于 `DrawingEnums.swift:46`（`thicknessRange`）；`TrendLineTool` 复用 `HorizontalLineTool.lineWidth(forThickness:)` 与 `dashPattern(for:)`。
- 严守 `DrawingStylePanelSourceGuardTests` T2b / spec G2：`isRenderableSubType(` 仅出现在既有 4 文件且 `UI/` 零命中；`DrawingStyleParams.swift` 灰态仅走 `uiLineSubTypeEnabled(` 与 `uiLabelModeEnabled(`。
- 严守 D153：`CONTRACT_VERSION` 保持 `"1.15"`，`PRAGMA user_version` 保持 `8`，零 DB 迁移。
- 严守四集等价不变量：`DrawingToolType.implemented == Set(DrawingToolRegistry.tools.keys) == DrawingStyleAvailability.toolsWithStyleMatrix == DrawingNodeGeometry.toolsWithNodes == [.horizontal, .trend]`。
- 严守 `DrawingTypeOverlay` 与 UI 守卫：`DrawingTypeOverlay.swift` 不得出现 `activeDrawingTool`，保留 `.accessibilityLabel("水平线")`，新增 `.accessibilityLabel("趋势线")`，使用三态 `.accessibilityValue(isDrawMode ? (isLit ? "画线态（当前工具）" : "画线态（未激活）") : "选择态")`。
- 若本片新增/删除 `#if canImport(UIKit)` 测试，Task 6 必须用 `python3 .github/scripts/uikit-expected-tests.py` 同步更新 `.github/scripts/catalyst-uikit-baseline.txt`、`catalyst-total-baseline.txt`（如超 `±30`）、`fixtures/pass-main-current.log` 与 `catalyst-gate.test.sh`。
- 文档内单行长度严格 `< 1500` 字符（兼容 `kimi-attest.sh` Read 分片限制）。

## Review Focus

1. **Liang-Barsky 裁剪与退化几何边界（Task 1）**：两锚屏幕坐标重合（`dx == 0 && dy == 0`）、`candleIndex.subtractingReportingOverflow(viewport.startIndex)` 溢出、非有限坐标、空 `mainChartFrame`、纯垂直（`dx == 0`）/ 纯水平（`dy == 0`）、向左射线（`dx < 0`）、角点相切（`t0 >= t1`）及 `hitTest` 仅测裁剪段 `[start, end]` 8pt 垂距。
2. **工具中立持久化与非破坏性消费投影（Tasks 1 & 3）**：`DrawingDefaultStyleColumn.decode` 两表用 `sanitized()` 保全 `.segment` 与 `.right`/`.left`；`commitPending` 与 `panelStyle` 用 `sanitized(for:)` 投影而不回写 `session.defaultStyle`；`DrawingStyleParams` 仅当 `hasAnyEnabledLabelMode(for: toolType)` 为真时归一化 `labelMode`（保护 `.trend` 下切线型不抹除水平线标注偏好）；撤销/重做原样恢复 `defaultDelta`。
3. **2 锚画制中间态与 D106 零橡皮筋预览（Tasks 2 & 4）**：第 1 锚落点不提交且立即刷新屏幕画出 `marks.count == 1, segments.count == 0`（`DrawingPendingGeometry.segments` 恒按 `.segment` 语义连相邻锚）；切周期、切工具、跨面板、切 `.select` 与人造混周期 `commitPending` 均丢弃 `pending` 且保留 `drawingModeActive` 与撤销栈。
4. **注册表全面替代 `.horizontal` 硬编码与 Q24 原下标保真（Tasks 1–4）**：`DrawingToolRegistry` 统一供给 `KLineView`、`DefaultDrawingInputController`、`DrawingEditRouter.isDrawingVisible`（3 处零留 `HorizontalLineTool.visibleGeometry`）、`DrawingNodeGeometry.toolsWithNodes`（Q24 `[proxy(0), real(1)]` 返回原下标 `1` + T-Drag 重合邻位退化拒交）；`DrawingLabelLayout.labelContent` 保持 `.horizontal` 专属并新增 `.trend` 负向锁死测试（D150）。
5. **双图标 `DrawingTypeOverlay` 与 `selectOrToggleTool` 开关一致（Tasks 3 & 5）**：点亮再点退入 `.select`，点未亮工具进 `.draw` 丢 `pending`、清选中且保深度 1 撤销栈（D103）；`DrawingStylePanel`、`ChartPanelsContainer`、21 个 §4 既有测试/源码守卫与 `DrawingTapHitShieldTests` 全数同步。

---

### Task 1：工具注册表、`TrendLineTool` 几何与命中、工具中立解码、`DrawingStyleAvailability` UI 维度

**Files:**
- Create: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingToolRegistry.swift`
- Create: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/TrendLineTool.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Models/Models.swift:50`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Models/DrawingEnums.swift:43-67`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingStyleAvailability.swift:1-108`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingObjectStyleEdit.swift:35-36`
- Modify: `ios/Contracts/Sources/KlineTrainerPersistence/Internal/DrawingDefaultStyleColumn.swift:25-46`
- Create: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/TrendLineToolTests.swift`
- Create: `ios/Contracts/Tests/KlineTrainerPersistenceTests/TrendLinePersistenceRoundtripTests.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingToolTypeCaseIterableTests.swift:29`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingUndoStackTests.swift:218-225`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingToolStyleMatrixTests.swift:29, 42-102`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingToolStyleMatrixGuardTests.swift:28`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingObjectStyleEditTests.swift:56-135`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingDefaultStyleSanitizeTests.swift:40-53`
- Modify: `ios/Contracts/Tests/KlineTrainerPersistenceTests/PendingDefaultStyleColumnTests.swift:168-174`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/TrainingEngineDrawingSessionTests.swift:362-392, 1147-1160`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingEditDurabilityGateTests.swift:124-138, 267-298`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingEditRouterTests.swift:341-357`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/NodeDragPreconditionsTests.swift:111-127`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/UpdateDrawingAnchorTests.swift:177-192`

**Interfaces:**
- Consumes: `DrawingTool` 协议、`HorizontalLineTool.lineWidth(forThickness:)`、`HorizontalLineTool.dashPattern(for:)`、`DrawingColorResolver.resolve(_:scheme:)`、`CoordinateMapper`、`DrawingDefaultStyle.thicknessRange`。
- Produces:
  - `@MainActor public enum DrawingToolRegistry { public static let tools: [DrawingToolType: any DrawingTool] }`
  - `@MainActor public struct TrendLineTool: DrawingTool { public static var type: DrawingToolType { .trend }; public var requiredAnchors: ClosedRange<Int> { 2...2 }; nonisolated static func clipSegmentPoints(p1: CGPoint, p2: CGPoint, subType: LineSubType, frame: CGRect) -> (start: CGPoint, end: CGPoint)?; nonisolated static func visibleSegment(for drawing: DrawingObject, mapper: CoordinateMapper) -> (start: CGPoint, end: CGPoint)? }`
  - `DrawingDefaultStyle.sanitized() -> DrawingDefaultStyle`
  - `DrawingStyleAvailability.ToolStyleRules.uiLineSubTypeEnabled: @Sendable (LineSubType) -> Bool`
  - `DrawingStyleAvailability.uiLineSubTypeEnabled(_ sub: LineSubType, toolType: DrawingToolType) -> Bool`
  - `DrawingStyleAvailability.uiLabelModeEnabled(_ mode: LabelMode, lineSubType: LineSubType, toolType: DrawingToolType) -> Bool`
  - `DrawingStyleAvailability.hasAnyEnabledLabelMode(for toolType: DrawingToolType) -> Bool`

- [ ] **Step 1: 编写失败测试覆盖 `TrendLineTool`（N7 / `clipSegmentPoints` / Review Focus #1）、`DrawingDefaultStyle.sanitized()`（Q17-1）、UI/有效性分叉（Q14-1）、三路径持久化（N10）与 §4 #1/#2/#3/#4(T2)/#5/#14/#16/#17/#18/#19/#20/#21**

在 `TrendLineToolTests.swift` 新增测试覆盖：
- `clipSegmentPoints` 与 `N7`: `.segment` / `.ray` / `.straight` 三档裁剪端点，含：
  - p1→p2 延长线超过 p2 的点：`.ray` / `.straight` 命中，`.segment` 不命中；
  - p1 反向延长线上的点：`.straight` 命中，`.ray` / `.segment` 均不命中；
  - 垂直两锚（同 `candleIndex` 不同 `price`）、水平两锚（同 `price` 不同 `candleIndex`）、反向射线（`a1.candleIndex < a0.candleIndex`）；
  - 主图框外脱靶与角点相切（`t0 >= t1`）返回 `nil`；
  - 两锚屏幕坐标重合（`dx == 0 && dy == 0`）与 `anchors.count < 2`、`subtractingReportingOverflow` 溢出、空 `mainChartFrame` 均 fail-closed 返回 `nil`。
在 `TrendLinePersistenceRoundtripTests.swift` 新增 `N10`：
- 2 锚 `.trend`（`.segment`）分别经 `finalize`（`drawings` 表）、`pending`（`pending_training` & `pending_replay` JSON blob）、`review`（`appendReviewDrawing` + `review_archive`）存 → 读，深度逐一断言 `anchors.count == 2` 及每锚的 `period` / `candleIndex` / `price`。
在既有测试更新 §4 #1/#2/#3/#5/#14/#16：
- `DrawingToolTypeCaseIterableTests.swift:29`: `[.horizontal, .trend]`；
- `DrawingUndoStackTests.swift:218-225`: 未实现工具改用 `.channel`，同步更新 `:220-222` 注释（去掉 `.trend` 与「非 `CaseIterable`」过时误述，参见 `Models.swift:37`）；
- `DrawingToolStyleMatrixGuardTests.swift:28`（§4 #4 T2）：因 `uiLineSubTypeEnabled` / `uiLabelModeEnabled` / `hasAnyEnabledLabelMode` 新增 3 处查表，将 `styleRules[` 断言计数从 **2** 更新为 **5**（且全部在 `DrawingStyleAvailability.swift`）；
- `DrawingToolStyleMatrixTests.swift`: `toolsWithStyleMatrix == [.horizontal, .trend]`、表外 11 个、`.trend` 三格 `uiLineSubTypeEnabled == true` / `renderableLineSubType == true` / 12 格 `normalizedLabelMode == .hidden` / `isEditableToolType(.trend) == true`（Q14-1）；
- `DrawingObjectStyleEditTests.swift:56-135`: 未实现工具改用 `.channel`/`.rect`、证明 `.trend` 可编辑且 `normalizedLabelMode(.trend, ...) == .hidden`；
- `DrawingDefaultStyleSanitizeTests.swift:40-53`: 未注册工具改用 `.channel`，另测 `.trend` 保留 `.segment` 并归一化 `.left -> .hidden`，测无参 `sanitized()` 保留 `.segment` 与 `.right` 并 clamp `thickness` 到 `1...5`；
- `PendingDefaultStyleColumnTests.swift:168-174`: `pending_training` 与 `pending_replay` 存 `(.segment, .right, thickness: 99)` 解码后保留 `.segment` 与 `.right` 且 `thickness == 5`（Q17-1）。
- `TrainingEngineDrawingSessionTests.swift:362-392, 1147-1160`（§4 #17）、`DrawingEditDurabilityGateTests.swift:124-138, 267-298`（§4 #18，L8 对照 `DrawingToolRegistry.tools` 或 `.horizontal`/`.trend`、未实现工具改用 `.channel`）、`DrawingEditRouterTests.swift:341-357`（§4 #19）、`NodeDragPreconditionsTests.swift:111-127`（§4 #20）、`UpdateDrawingAnchorTests.swift:177-192`（§4 #21）：将上述把 `.trend` 当「未实现工具」的 premise 与 fixture 统一切到 `.channel`，保留各自 fail-closed / 保留未来字段不删等既有契约不变。

- [ ] **Step 2: 运行定向 `swift test` 验证上述测试失败（红灯）**

Run（sandbox）: `swift test --package-path ios/Contracts --filter "TrendLineToolTests|TrendLinePersistenceRoundtripTests|DrawingToolTypeCaseIterableTests|DrawingToolStyleMatrixTests|DrawingToolStyleMatrixGuardTests|DrawingObjectStyleEditTests|DrawingDefaultStyleSanitizeTests|PendingDefaultStyleColumnTests|TrainingEngineDrawingSessionTests|DrawingEditDurabilityGateTests|DrawingEditRouterTests|NodeDragPreconditionsTests|UpdateDrawingAnchorTests"`
Expected: FAIL（`TrendLineTool` / `DrawingToolRegistry` / `uiLineSubTypeEnabled` / `sanitized()` 尚未实现，且 §4 旧断言已变更）。

- [ ] **Step 3: 实现 `TrendLineTool`、`DrawingToolRegistry`、`DrawingToolType.implemented`、`DrawingDefaultStyle.sanitized()`、`DrawingDefaultStyleColumn.decode` 与 `DrawingStyleAvailability` 扩展**

1. `Models.swift:50`: `public static let implemented: Set<DrawingToolType> = [.horizontal, .trend]`。
2. `DrawingEnums.swift:43-67`: 添加 `public func sanitized() -> DrawingDefaultStyle`（仅对 `thickness` clamp 到 `Self.thicknessRange`，绝不再写 `1...5`）；`sanitized(for toolType:)` 先调 `var out = sanitized()` 再检查 `isRenderableSubType` 与 `normalizedLabelMode`。
3. `DrawingDefaultStyleColumn.swift:31, 39-44`: 将 `:31`、`:44` 两处 `.sanitized(for: .horizontal)` 改为 `.sanitized()`（保留 `sanitized(` 标识符以过 `g5c` 守卫），并更新 `:39-43` 警告注释（去掉过时的「P1c 必须回来重判 `.horizontal`」，改为工具中立解码 + 使用点投影说明）。
4. `DrawingStyleAvailability.swift`:
   - `ToolStyleRules` 增加 `let uiLineSubTypeEnabled: @Sendable (LineSubType) -> Bool`；
   - `styleRules` 增加 `.trend: ToolStyleRules(renderableLineSubType: { _ in true }, uiLineSubTypeEnabled: { _ in true }, labelModeEnabled: { _, _ in false })`；
   - `.horizontal` 设 `uiLineSubTypeEnabled: horizontalLineSubTypeEnabled`；
   - 新增 `uiLineSubTypeEnabled(_ sub:toolType:)`、`uiLabelModeEnabled(_ mode:lineSubType:toolType:)`、`hasAnyEnabledLabelMode(for toolType:)`（后者检查 `LineSubType.allCases` 下是否存在非 `.hidden` 且 `rules.labelModeEnabled(mode, sub)` 为真）；表外工具一律 fail-closed 返回 `false`。
   - 原 `horizontalLineSubTypeEnabled`、`horizontalLabelModeEnabled` 与两参 `normalizedLabelMode` 原样保留，同步更新 `:1-3, 43, 52, 84-86` 承载性注释（水平线 + 趋势线；未注册示例改用 `.channel`），并同步更新 `DrawingObjectStyleEdit.swift:35-36` 注释（未注册保留标注的示例改 `.channel`，说明 `.trend` 按矩阵归 `.hidden`）。
5. `TrendLineTool.swift`（仅 `import CoreGraphics`）：
   - 实现 `nonisolated static func clipSegmentPoints(p1: CGPoint, p2: CGPoint, subType: LineSubType, frame: CGRect) -> (start: CGPoint, end: CGPoint)?` 执行有限性、`frame` 非空、`dx == 0 && dy == 0` 退化检查与 Liang-Barsky 四边界裁剪（`.segment: 0...1`、`.ray: 0...∞`、`.straight: -∞...∞`、裁剪后 `t0 < t1`）；
   - `visibleSegment(for drawing: DrawingObject, mapper: CoordinateMapper)` 按 spec D146 第 2 条完成 `anchors.count >= 2` 与 `subtractingReportingOverflow` 守卫并换算 `(p1, p2)` 后，委托 `clipSegmentPoints` 返回裁剪线段；
   - `render` 调用 `visibleSegment`，颜色用 `DrawingColorResolver.resolve(drawing.colorToken, scheme: scheme)`（不因 `isSelected` 变蓝），线宽/虚线直接调用 `HorizontalLineTool.lineWidth` / `dashPattern`，`strokePath()`；
   - `hitTest` 调用 `visibleSegment`，计算点到 `[start, end]` 线段最短欧氏距离 `<= Self.hitTolerance`（`8`pt）；
   - `isVisible` 返回 `Self.visibleSegment(for: drawing, mapper: mapper) != nil`。
6. `DrawingToolRegistry.swift`（仅 `import CoreGraphics`）：
   - `static let tools: [DrawingToolType: any DrawingTool] = [.horizontal: HorizontalLineTool(), .trend: TrendLineTool()]`。

- [ ] **Step 4: 运行 Task 1 全部测试验证转绿**

Run（sandbox）: `swift test --package-path ios/Contracts --filter "TrendLineToolTests|TrendLinePersistenceRoundtripTests|DrawingToolTypeCaseIterableTests|DrawingUndoStackTests|DrawingToolStyleMatrixTests|DrawingToolStyleMatrixGuardTests|DrawingObjectStyleEditTests|DrawingDefaultStyleSanitizeTests|PendingDefaultStyleColumnTests|PersistenceDecoderBoundaryGuardTests|TrainingEngineDrawingSessionTests|DrawingEditDurabilityGateTests|DrawingEditRouterTests|NodeDragPreconditionsTests|UpdateDrawingAnchorTests"`
Expected: PASS（0 failures，编译器零 `error:`；说明：`DrawingNodeGeometryTests` 的 `implemented == toolsWithNodes` 于紧随的 Task 2 同步更新，Task 2/3/5 后跑全量 `swift test`）。

- [ ] **Step 5: 提交 Task 1**

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/Models/Models.swift \
  ios/Contracts/Sources/KlineTrainerContracts/Models/DrawingEnums.swift \
  ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingToolRegistry.swift \
  ios/Contracts/Sources/KlineTrainerContracts/Drawing/TrendLineTool.swift \
  ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingStyleAvailability.swift \
  ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingObjectStyleEdit.swift \
  ios/Contracts/Sources/KlineTrainerPersistence/Internal/DrawingDefaultStyleColumn.swift \
  ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/ \
  ios/Contracts/Tests/KlineTrainerContractsTests/TrainingEngineDrawingSessionTests.swift \
  ios/Contracts/Tests/KlineTrainerPersistenceTests/PendingDefaultStyleColumnTests.swift \
  ios/Contracts/Tests/KlineTrainerPersistenceTests/TrendLinePersistenceRoundtripTests.swift
git commit -m "feat(drawing): add TrendLineTool, DrawingToolRegistry, tool-neutral style decode and UI rules"
```

---

### Task 2：`DefaultDrawingInputController` 注册表驱动、`DrawingPendingGeometry` 与节点几何扩展

**Files:**
- Create: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingPendingGeometry.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DefaultDrawingInputController.swift:4, 38-52`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingNodeGeometry.swift:25`
- Create: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingPendingGeometryTests.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DefaultDrawingInputControllerTests.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingToolStyleMatrixGuardTests.swift:80-98`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingNodeGeometryTests.swift:30, 127-135`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingNodeDragGeometryTests.swift`

**Interfaces:**
- Consumes: `DrawingToolRegistry.tools`、`TrendLineTool.clipSegmentPoints(p1:p2:subType:frame:)`、`DrawingNodeGeometry.NodeMark`、`HorizontalLineTool.lineWidth` / `dashPattern`。
- Produces:
  - `@MainActor public enum DrawingPendingGeometry { public struct Segment: Equatable { public let start: CGPoint; public let end: CGPoint }; public struct Elements: Equatable { public let marks: [DrawingNodeGeometry.NodeMark]; public let segments: [Segment] }; public static func elements(anchors: [DrawingAnchor], mapper: CoordinateMapper) -> Elements }`
  - `DefaultDrawingInputController.shouldCommit(current:tool:)` 读取 `DrawingToolRegistry.tools[tool]?.requiredAnchors.lowerBound`
  - `DrawingNodeGeometry.toolsWithNodes == [.horizontal, .trend]`

- [ ] **Step 1: 编写失败测试（Q12 守卫、`DrawingPendingGeometry` N1/N3、Q21/Q24、T-Drag 重合守卫、§4 #4(T1f)/#6）**

- `DrawingToolStyleMatrixGuardTests.swift:80-98`（§4 #4 `T1f` → **G1**）：`Sources/` 全目录 `minAnchors(` == 0，且 `DefaultDrawingInputController.swift` 必调 `DrawingToolRegistry.tools[`、不得出现 `styleRules`（`T2` 已随 Task 1 同步）。
- `DefaultDrawingInputControllerTests.swift`：`.trend` 1 锚时 `shouldCommit == false`，2 锚时 `true`；未实现 `.channel` 恒 `false`。
- `DrawingPendingGeometryTests.swift`（N1 / N3）：1 个在屏 pending 锚点 → `marks == [.real(index: 0, at: p)]` 且 `segments.isEmpty`；1 个左出屏 pending 锚点 → `marks == [.proxy(index: 0, ...)]` 且 `segments.isEmpty`；2 个 pending 锚点仅按 `.segment` 语义裁相邻段（不随 `.ray`/`.straight` 外延，D106）。
- `DrawingNodeGeometryTests.swift`（§4 #6、Q21-1、Q24-1）：
  - `:30` 更新为 `toolsWithNodes == [.horizontal, .trend]`；`:127-135`（`unregisteredToolHasNoNodes`）把未登记占位工具从 `.trend` 改为 `.channel`；
  - Q21-1：2 锚 `.trend` `marks.count == 2` 且坐标精确等于 `indexToX`/`priceToY`；两锚距 4pt（均 `<= 11pt`）分别偏近 0 / 偏近 1 返回较近下标，严格等距返 `0`；
  - Q24-1：`anchors = [a0(左出屏), a1(屏内)]` → `marks == [.proxy(0), .real(1)]`，点 `a1` 处 `hitTestNode == 1`（绝非 `0`）。
- `DrawingNodeDragGeometryTests.swift`：补充 `.trend` 拖动第 0 锚到第 1 锚同屏坐标时 `DrawingNodeDrag.producesRealNode == false`（不生成零长度退化线，Review Focus #1/#4）。

- [ ] **Step 2: 运行测试验证失败（红灯）**

Run（sandbox）: `swift test --package-path ios/Contracts --filter "DefaultDrawingInputControllerTests|DrawingToolStyleMatrixGuardTests|DrawingPendingGeometryTests|DrawingNodeGeometryTests|DrawingNodeDragGeometryTests"`
Expected: FAIL。

- [ ] **Step 3: 实现 `DefaultDrawingInputController`、`DrawingPendingGeometry` 与 `DrawingNodeGeometry.toolsWithNodes`**

1. `DefaultDrawingInputController.swift:4, 38-52`: 删除 `minAnchors(for:)`，按 spec D145 第 3 条更新 `shouldCommit(current:tool:)` 查询 `DrawingToolType.implemented.contains(tool)` 与 `DrawingToolRegistry.tools[tool]` 的 `requiredAnchors.lowerBound`，并同步更新 `:4` 与 `:38` 头部/方法注释（去掉「显式 enum→最小锚数 / requiredAnchors 非 enum 可达」过时辩护，说明改为查询 `DrawingToolRegistry.tools[tool]?.requiredAnchors` 单一真相）。
2. `DrawingNodeGeometry.swift:25`: `toolsWithNodes` 改为 `[.horizontal, .trend]`（检查 `DrawingNodeDrag.swift` 如存在 `.horizontal` 硬编码则同样收口为通用 `tool.isVisible` / `toolsWithNodes`）。
3. `DrawingPendingGeometry.swift`（仅 `import CoreGraphics`）：
   - `Segment: Equatable { public let start: CGPoint; public let end: CGPoint }`
   - `Elements: Equatable { public let marks: [DrawingNodeGeometry.NodeMark]; public let segments: [Segment] }`
   - 遍历 `anchors` 复用 `subtractingReportingOverflow` 与 `isFinite`、按主图 `x` 内外区分 `.real` vs `.proxy`（y 出界或非有限跳过）；
   - 相邻合法锚点 `(i, i+1)` 统一调用 `TrendLineTool.clipSegmentPoints(p1:p2:subType: .segment, frame: mainChartFrame)` 生成线段，**严禁按外延线型投影（D106）**。

- [ ] **Step 4: 运行测试验证通过（绿灯）**

Run（sandbox）: `swift test --package-path ios/Contracts --filter "DefaultDrawingInputControllerTests|DrawingToolStyleMatrixGuardTests|DrawingPendingGeometryTests|DrawingNodeGeometryTests|DrawingNodeDragGeometryTests"`
Expected: PASS。

- [ ] **Step 5: 提交 Task 2**

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/Drawing/DefaultDrawingInputController.swift \
  ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingPendingGeometry.swift \
  ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingNodeGeometry.swift \
  ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/
git commit -m "feat(drawing): generalize input anchors, node registry and D106 pending geometry"
```

---

### Task 3：`DrawingEditRouter` 注册表化、消费投影、`selectOrToggleTool` 与 `DrawingLabelLayout` 边界

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingEditRouter.swift:17, 50, 184-194, 249, 299-348, 366-391`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingSession.swift:303-326`（严守无 `public func` 守卫）
- Create: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/TrendLineEditRouterTests.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingLabelLayoutTests.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingSessionSourceGuardTests.swift:73`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/TrainingEngineDrawingSessionTests.swift:959, 962, 1009`

**Interfaces:**
- Consumes: `DrawingToolRegistry.tools`、`DrawingDefaultStyle.sanitized(for:)`、`DrawingSession` internal mutators (`setMode`, `activate(tool:)`, `commitPending`)、`TrainingEngine`。
- Produces:
  - `DrawingEditRouter.isDrawingVisible(_ drawing: DrawingObject, mapper: CoordinateMapper) -> Bool`（`private static`）
  - `DrawingEditRouter.panelToolType(engine: TrainingEngine) -> DrawingToolType`（`static`）
  - `DrawingEditRouter.panelStyle(engine: TrainingEngine) -> DrawingDefaultStyle`（按 `panelToolType` 投影 `defaultStyle` 而不改写 `session.defaultStyle`）
  - `DrawingEditRouter.selectOrToggleTool(_ tool: DrawingToolType, engine: TrainingEngine)`（`static`）

- [ ] **Step 1: 编写失败测试（Q16-1 / N4 / N4b / N5 / N8 / N9 / Q18-1..9 / Q10-1 / Q24-1 拖动 / T-UI-router / §4 #9/#10）**

- `DrawingSessionSourceGuardTests.swift:73` 与 `TrainingEngineDrawingSessionTests.swift:959, 962, 1009`（§4 #9/#10 / G3）：把 `"HorizontalLineTool.visibleGeometry("` 断言更新为 `"isDrawingVisible("`，另加断言 `DrawingEditRouter.swift` 中 `"HorizontalLineTool.visibleGeometry("` 出现 **0** 次。
- `DrawingLabelLayoutTests.swift`（D150 / Q10-1）：给 `.trend` 赋予 `.left`/`.right`/`.show` 均返 `labelContent == nil`，对照 `.horizontal` + `.right` 返非 `nil`。
- `TrendLineEditRouterTests.swift`（host 全覆盖）：
  - `Q16-1`: `commitPendingAndSelect` 落 `.trend` + `.segment` → 选中 → `applyStyle` 改样式 → `toggleLockSelected` 加/解锁 → `deleteSelected` 删除（N9）；
  - `N4` / `N4b`: `engineMultiPeriod()` `.toSmaller` 切周期丢 pending 且保 `.trend` + `.draw`；人造 `[m3, m60]` 送 `commitPending` 返回 `nil`；
  - `N5`: `.trend` 落 1 锚 → `selectOrToggleTool(.horizontal, engine:)` 丢 pending 且 `activeDrawingTool == .horizontal`、`mode == .draw`；
  - `N8`: `applyPanelStyleMutation` 修改趋势线颜色/粗细/线样式/线型（含 `.segment`）持久落盘到 `engine.drawings[0]`；
  - `Q18-1..9`: 涵盖全套 8 档（含 `savePending` + 重新解码真写盘读回 `.segment`、↩/↪ 后 `defaultStyle` 规范值不变）与第 ⑨ 档（`.right` 经 `.trend` 改线型后切回 `.horizontal` 仍是 `.right`）；
  - `Q24-1` + `T-Drag`: `[a0(左出屏), a1(屏内)]` 拖节点 `1` 只改 `anchors[1]` 保持 `anchors[0]` 不变，分别拖 0/1 节点各入 1 条撤销记录，拖到重合 fail-closed 不留幽灵线；
  - `T-UI`: `selectOrToggleTool` 点亮→`.select`、切工具→`.draw` 保留深度 1 撤销栈（D103）、未实现工具 `.channel` no-op；
  - 四集等价不变量断言：`implemented == Set(DrawingToolRegistry.tools.keys) == toolsWithStyleMatrix == toolsWithNodes`。

- [ ] **Step 2: 运行测试验证失败（红灯）**

Run（sandbox）: `swift test --package-path ios/Contracts --filter "TrendLineEditRouterTests|DrawingLabelLayoutTests|DrawingSessionSourceGuardTests|TrainingEngineDrawingSessionTests"`
Expected: FAIL。

- [ ] **Step 3: 实现 `DrawingEditRouter`、`DrawingSession.commitPending` 投影与守卫同步**

1. `DrawingSession.swift:303-326`（`commitPending`）：保持 `self.defaultStyle` 原样不变，落线构造使用 `let s = defaultStyle.sanitized(for: tool)` 再传给 `base.withStyle(s)`（遵守 `base.withStyle(s)` 源码守卫），并同步更新 `:308` 注释（去掉「水平线单锚实际触发不到」，说明多锚 `.trend` 下混周期拒绝真实可达）。
2. `DrawingEditRouter.swift`：
   - 新增 `private static func isDrawingVisible(_ drawing: DrawingObject, mapper: CoordinateMapper) -> Bool` 查 `DrawingToolRegistry.tools[drawing.toolType]?.isVisible(drawing: drawing, mapper: mapper) ?? false`；
   - 将 `:50`、`249`、`382` 三处 `HorizontalLineTool.visibleGeometry(for:mapper:) != nil` 替换为 `isDrawingVisible(...)`（严格保持各处既有 `mapper` 来源与 `candidate` 顺序），并同步更新文件 `:17` 头部注释（将「判据复用 HorizontalLineTool.visibleGeometry」改为说明经 `DrawingToolRegistry.tools[drawing.toolType]?.isVisible` 统一派发、`isDrawingVisible`）；
   - 新增 `static func panelToolType(engine: TrainingEngine) -> DrawingToolType`（`.select` + 非空 `uniqueSelected` 返回 `d.toolType`，否则 `session.activeDrawingTool ?? .horizontal`）；
   - 更新 `panelStyle(engine:)` 默认分支返 `engine.drawingSession.defaultStyle.sanitized(for: panelToolType(engine: engine))`；
   - 检查 `applyPanelStyleMutation`（`.draw` 分支仅改写规范 `session.defaultStyle` 后再对当前选中新线最佳努力投影或沿用既有实现保证 Q18 ⑧ / ⑨）：在 `.draw` 分支给选中新线 `d` 套 mutation 时，`mutate` 套到 `d` 的风格上并经 `d.withStyle` 校验，不反向把水平线投影写回 `session.defaultStyle`；
   - 新增 `static func selectOrToggleTool(_ tool: DrawingToolType, engine: TrainingEngine)` 按 spec D151 第 3 条实现。

- [ ] **Step 4: 运行测试验证通过（绿灯）**

Run（sandbox）: `swift test --package-path ios/Contracts --filter "TrendLineEditRouterTests|DrawingLabelLayoutTests|DrawingSessionSourceGuardTests|TrainingEngineDrawingSessionTests|DrawingEditRouterTests|NodeDragEditRouterGateTests|DrawingCommitRouteTests|DrawingSessionTests|DrawingAutoSelectSourceGuardTests"`
Expected: PASS。

- [ ] **Step 5: 提交 Task 3**

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingEditRouter.swift \
  ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingSession.swift \
  ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/ \
  ios/Contracts/Tests/KlineTrainerContractsTests/TrainingEngineDrawingSessionTests.swift
git commit -m "feat(drawing): route visibility, style projection and tool toggle via registry"
```

---

### Task 4：渲染态与 `KLineView` / `ChartContainerView` 多锚接线与中间态绘制

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/KLineRenderState.swift:1-86`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/RenderStateBuilder.swift:1-303`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/KLineView.swift:63-67, 149-155`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/KLineView+Drawing.swift:1-84`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/ChartContainerView.swift:186-244, 360-385`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Render/KLineViewCompileTests.swift:39-45`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Render/ChartContainerViewDrawingSessionTests.swift:81-113`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingSessionSourceGuardTests.swift`
- Create: `ios/Contracts/Tests/KlineTrainerContractsTests/Render/RenderStatePendingAnchorsTests.swift`

**Interfaces:**
- Consumes: `DrawingToolRegistry.tools`、`DrawingPendingGeometry.elements`、`DrawingNodeRenderer.draw`、`HorizontalLineTool.lineWidth` / `dashPattern`、`DrawingColorResolver.resolve`、`DrawingDefaultStyle.sanitized(for:)`.
- Produces:
  - `KLineRenderState.pendingAnchors: [DrawingAnchor]`（默认 `[]`，`.empty` 为 `[]`）
  - `KLineRenderState.pendingStyle: DrawingDefaultStyle`（默认 `DrawingDefaultStyle()`，`.empty` 为 `DrawingDefaultStyle()`）
  - `RenderStateBuilder.visiblePendingAnchors(engine: TrainingEngine, panel: PanelId) -> [DrawingAnchor]`
  - `KLineView.drawingTools: [DrawingToolType: any DrawingTool]`（只读转发 `DrawingToolRegistry.tools`）
  - `KLineView.drawPendingDrawing(ctx:mapper:pendingAnchors:scheme:colorToken:thickness:lineStyle:)`

- [ ] **Step 1: 编写失败测试（N6 跨面板丢 pending / `RenderStateBuilder.visiblePendingAnchors` & `pendingStyle` / §4 #8/#12 / G5 订阅）**

- `KLineViewCompileTests.swift:39-45`（§4 #8）：翻转断言 `.horizontal` 与 `.trend` 均已在 `DrawingToolRegistry.tools` / `KLineView.drawingTools` 中，而未实现的 `.channel` 为 `nil`。
- `ChartContainerViewDrawingSessionTests.swift:81-113`（§4 #12）：两处未实现工具 premise 均改用 `.channel`；新增 Catalyst/UIKit 测试验证 `.trend` 第 1 下不提交且 `renderState.pendingAnchors.count == 1`，第 2 下提交（N1 / N2）并选中，跨面板落第 2 锚丢弃第 1 锚（N6）。
- `RenderStatePendingAnchorsTests.swift`（host 可跑）：
  - `visiblePendingAnchors` 在 `.draw` + 同面板 + 同周期返回 `pendingAnchors`，在 `.select` / `drawingModeActive == false` / 异面板 / 混周期返回 `[]`；
  - `RenderStateBuilder.make` 在 `pendingAnchors` 非空时把 `pendingStyle` 设为 `defaultStyle.sanitized(for: activeDrawingTool ?? .horizontal)`，为空时设为 `DrawingDefaultStyle()`；
  - `DrawingSessionSourceGuardTests` 扩充断言 **G5**：`ChartContainerView.swift` 在 `guard bounds.width > 0` 之前读取 `pendingAnchors`、`pendingAnchorPanel`、`defaultStyle`、`activeDrawingTool` 与 `mode`（索引严格 `<` 比较）。

- [ ] **Step 2: 运行测试验证失败（红灯）**

Run（sandbox）: `swift test --package-path ios/Contracts --filter "KLineViewCompileTests|RenderStatePendingAnchorsTests|DrawingSessionSourceGuardTests"`
Expected: FAIL。

- [ ] **Step 3: 实现 `KLineRenderState`、`RenderStateBuilder`、`KLineView`、`KLineView+Drawing` 与 `ChartContainerView` 改动**

1. `KLineRenderState.swift`: 增加 `public let pendingAnchors: [DrawingAnchor]` 与 `public let pendingStyle: DrawingDefaultStyle`，向后兼容 `init(..., pendingAnchors: [DrawingAnchor] = [], pendingStyle: DrawingDefaultStyle = DrawingDefaultStyle())`，`.empty` 传 `[]` / `DrawingDefaultStyle()`。
2. `RenderStateBuilder.swift`: 实现 `@MainActor static func visiblePendingAnchors(engine: TrainingEngine, panel: PanelId) -> [DrawingAnchor]` 按 spec D147 第 2 条，在 `make` 中写入 `pendingAnchors`，并将 `pendingStyle` 写为 `pendingAnchors.isEmpty ? DrawingDefaultStyle() : engine.drawingSession.defaultStyle.sanitized(for: engine.drawingSession.activeDrawingTool ?? .horizontal)`。
3. `KLineView.swift:63-67, 149-155`: `static var drawingTools: [DrawingToolType: any DrawingTool] { DrawingToolRegistry.tools }`，并更新 `:63-66` 注释为「只读转发跨平台单一真相 `DrawingToolRegistry.tools`」；在 `draw(_:)` 中 `drawSelectionNodes` 之后、`drawCrosshair` 之前直接读取 `renderState.pendingStyle`（`colorToken` / `thickness` / `lineStyle`）调用 `drawPendingDrawing`（若 `renderState.pendingAnchors` 非空，不新增非 `renderState` 通道）。
4. `KLineView+Drawing.swift`: 新增 `drawPendingDrawing(...)` 调用 `DrawingPendingGeometry.elements(anchors: pendingAnchors, mapper: mapper)`，依次用 `DrawingColorResolver` + `HorizontalLineTool.lineWidth` / `dashPattern` 绘制 `elements.segments`，再调 `DrawingNodeRenderer.draw(ctx:marks:scheme:clipTo:)`（保持 `drawSelectionNodes` 与 `drawing.toolType == .horizontal` 标签绘制不动）。
5. `ChartContainerView.swift`:
   - `rebuildRenderState`: 在 `guard bounds.width > 0, bounds.height > 0` **之前** 读取 `_ = engine.drawingSession.pendingAnchors`、`_ = engine.drawingSession.pendingAnchorPanel`、`_ = engine.drawingSession.defaultStyle`、`_ = engine.drawingSession.activeDrawingTool` 与 `_ = engine.drawingSession.mode`；
   - `handleDrawingTap` `.draw` 分支：当 `!inputController.shouldCommit(current: session.pendingAnchors, tool: tool)` 时先调用 `rebuildRenderState(bounds: view.bounds)` 再 `return`。

- [ ] **Step 4: 运行 host 测试验证通过（绿灯）**

Run（sandbox）: `swift test --package-path ios/Contracts --filter "KLineViewCompileTests|RenderStatePendingAnchorsTests|DrawingSessionSourceGuardTests|RenderState"`
Expected: PASS。

- [ ] **Step 5: 提交 Task 4**

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/Render/ \
  ios/Contracts/Tests/KlineTrainerContractsTests/
git commit -m "feat(render): wire DrawingToolRegistry and D106 pending anchor rendering"
```

---

### Task 5：`DrawingStyleParams` tool-aware 化、双图标 `DrawingTypeOverlay` 与容器/守卫同步

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/DrawingStyleParams.swift:12-49, 142`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/DrawingTypeOverlay.swift:1-51`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/DrawingStylePanel.swift:15-42`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingView.swift:641-666, 867-972`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Render/DrawingStylePanelSourceGuardTests.swift:87, 262, 333`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Render/DrawingInteractionUISourceGuardTests.swift:34-99, 205-224`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Render/DrawingTapHitShieldTests.swift:180, 341-435`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Render/DrawingLayoutInvariantTests.swift:79-88`

**Interfaces:**
- Consumes: `DrawingStyleAvailability.uiLineSubTypeEnabled`、`uiLabelModeEnabled`、`hasAnyEnabledLabelMode`、`normalizedLabelMode(_:lineSubType:toolType:)`、`DrawingEditRouter.panelToolType(engine:)`、`DrawingEditRouter.selectOrToggleTool(_:engine:)`、`DrawingToolType.implemented`。
- Produces:
  - `DrawingStyleParams(style:enabled:toolType:scheme:onChange:)`
  - `DrawingTypeOverlay(activeTool:isDrawMode:onSelectTool:onTogglePosition:)`
  - `DrawingStylePanel(session:..., toolType: DrawingToolType, ..., onSelectTool: (DrawingToolType) -> Void, ...)`
  - `ChartPanelsContainer(..., toolType: DrawingToolType, ..., onSelectTool: (DrawingToolType) -> Void, ...)`

- [ ] **Step 1: 更新并编写 UI 源码守卫与容器测试（§4 #7/#11/#13/#15、G2、G4）**

- `DrawingStylePanelSourceGuardTests.swift`（§4 #7 / G2 / G4）：
  - `:87` 改为检查 `uiLabelModeEnabled(` / `uiLineSubTypeEnabled(` / `hasAnyEnabledLabelMode(` / 3-arg `normalizedLabelMode(current:`，并断言 `DrawingStyleParams.swift` **禁止**出现 `horizontalLineSubTypeEnabled(`、`horizontalLabelModeEnabled(`、`isRenderableSubType(` 与 2-arg `normalizedLabelMode(`；
  - `:262` 对齐新 `DrawingStyleParams(style: style, enabled: styleEnabled, toolType: toolType,`；
  - `:333` 断言 2 处 `DrawingTypeOverlay(activeTool: session.activeDrawingTool, isDrawMode: session.mode == .draw,`。
- `DrawingInteractionUISourceGuardTests.swift:34-99, 205-224`（§4 #11）：
  - `setMode(` 与 `.activate(tool:` 收敛在 `DrawingEditRouter.selectOrToggleTool`，`TrainingView.swift` 零直调；
  - `DrawingTypeOverlay.swift` 按 `[.horizontal, .trend]` 各绑定 `isLit`、不含 `activeDrawingTool` 标识符；
  - `panelRoutesByMode`（`:219-220`）把 `TrainingView` 切片终点锚从 `onToggleMode:` 更新为 `onSelectTool:`（因 `onToggleMode:` 已随新回调签名移除）。
- `DrawingTapHitShieldTests.swift:180, 341-435`（§4 #13）与 `DrawingLayoutInvariantTests.swift:79-88`（§4 #15）：同步 `ChartPanelsContainer` 新参数并检查 `.accessibilityLabel("趋势线")` 及三态 `accessibilityValue`（`"画线态（当前工具）"` / `"画线态（未激活）"` / `"选择态"`）。

- [ ] **Step 2: 运行 host 守卫测试验证先红后改或按 TDD 顺序确认改动点**

Run（sandbox）: `swift test --package-path ios/Contracts --filter "DrawingStylePanelSourceGuardTests|DrawingInteractionUISourceGuardTests"`
Expected: FAIL（源码守卫指向尚未更新的 `UI/` 文件）。

- [ ] **Step 3: 实现 `DrawingStyleParams`、`DrawingTypeOverlay`、`DrawingStylePanel` 与 `TrainingView` 改动**

1. `DrawingStyleParams.swift`:
   - 增加 `let toolType: DrawingToolType`；
   - `:39` `enabled: { DrawingStyleAvailability.uiLineSubTypeEnabled($0, toolType: toolType) }`；
   - `:46` 切线型回调内先判断 `if DrawingStyleAvailability.hasAnyEnabledLabelMode(for: toolType)` 再调 `normalizedLabelMode(current: $0.labelMode, lineSubType: picked, toolType: toolType)`；
   - `:142` `let on = DrawingStyleAvailability.uiLabelModeEnabled(mode, lineSubType: style.lineSubType, toolType: toolType)`。
2. `DrawingTypeOverlay.swift:1-51`:
   - 同步更新 `:1-8, 26` 头部/行间注释（从「仅 1 个水平线图标」改为说明展示已实现双工具 `[.horizontal, .trend]`）；
   - 接收 `activeTool: DrawingToolType?`、`isDrawMode: Bool`、`onSelectTool: (DrawingToolType) -> Void`、`onTogglePosition: () -> Void`（视图内零 `activeDrawingTool` 标识符）；
   - 按 `[.horizontal, .trend]` 渲染两枚按钮：`minus`（`.accessibilityLabel("水平线")`）与 `line.diagonal`（`.accessibilityLabel("趋势线")`），`let isLit = isDrawMode && activeTool == t`，均带 `.accessibilityValue(isDrawMode ? (isLit ? "画线态（当前工具）" : "画线态（未激活）") : "选择态")`。
3. `DrawingStylePanel.swift` 与 `TrainingView.swift`（`chartPanels` + `ChartPanelsContainer`）：
   - 新增 `toolType: DrawingToolType` / `onSelectTool: (DrawingToolType) -> Void` 透传链（`TrainingView.chartPanels` 传入 `toolType: DrawingEditRouter.panelToolType(engine: engine)`、`onSelectTool: { DrawingEditRouter.selectOrToggleTool($0, engine: engine) }`），移除 `TrainingView.swift` 旧 `onToggleMode` 闭包。

- [ ] **Step 4: 运行 host 全量测试验证 UI 守卫全绿**

Run（sandbox）: `swift test --package-path ios/Contracts`
Expected: PASS（全 host 单测通过、`Executed N tests, with 0 failures`）。

- [ ] **Step 5: 提交 Task 5**

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/UI/ \
  ios/Contracts/Tests/KlineTrainerContractsTests/Render/
git commit -m "feat(ui): wire tool-aware DrawingStyleParams and dual-tool DrawingTypeOverlay"
```

---

### Task 6：15 项变异验证、Catalyst 基线四制品同步、三绿门与验收清单落地

**Files:**
- Modify（按实测增减生成，禁止手改）: `.github/scripts/catalyst-uikit-baseline.txt`
- Modify（若增超 ±30 或重裁门日志）: `.github/scripts/catalyst-total-baseline.txt`, `.github/scripts/fixtures/pass-main-current.log`, `.github/scripts/catalyst-gate.test.sh`
- Create: `docs/superpowers/acceptance/2026-11-27-drawing-tools-p1c-4-trendline.md`

**Interfaces:**
- Consumes: Tasks 1–5 全部产出的源码、单测、源码守卫与 `.github/scripts/` 门禁脚本。
- Produces: 三绿门实测日志、15 项变异逐条红绿记录、Catalyst 基线同步提交、正式中文验收清单骨架。

- [ ] **Step 1: 逐条执行 spec §5.4 全部 15 项变异验证**

对每条变异临时注入单行破坏 → 跑对应定向测试确认精确失败（记录红掉测试名）→ `git checkout -- <file>` 还原 → 再跑还原后测试绿（绝不遗留脏改）。

- [ ] **Step 2: 跑 Mac Catalyst 全量套件并同步 UIKit 基线四制品**

Run（`BypassSandbox: true`，如签名/derivedData 需外部缓存先尝试 sandboxed，必要时用 `mktemp -d` derivedData）：
1. 运行 `.github/scripts/catalyst-gate.sh` 或等效：
   ```bash
   DERIVED=$(mktemp -d)
   xcodebuild test -scheme KlineTrainerContracts-Package \
     -destination 'platform=macOS,variant=Mac Catalyst' \
     -only-testing:KlineTrainerContractsTests \
     -derivedDataPath "$DERIVED"
   ```
2. 若新增/变更 UIKit-gated 测试导致 baseline diff：运行 `python3 .github/scripts/uikit-expected-tests.py` 重新生成 `.github/scripts/catalyst-uikit-baseline.txt`；若总数偏移超 `±30` 同步 `catalyst-total-baseline.txt`、`fixtures/pass-main-current.log`、`catalyst-gate.test.sh`。

- [ ] **Step 3: 干净态跑齐三绿门（clean build，均在最终提交后实测）**

1. Host：`swift test --package-path ios/Contracts`（查 `Executed N tests, with 0 failures` 与零编译器 `error:`）。
2. Catalyst：独立 `mktemp -d` `-derivedDataPath` 干净跑 `KlineTrainerContractsTests` 全通（覆盖 `ChartContainerView` / `DrawingStyleParams` / `DrawingTypeOverlay` / `DrawingTapHitShieldTests` / `DrawingLayoutInvariantTests`）。
3. Gate scripts：`bash .github/scripts/catalyst-gate.sh && bash .github/scripts/catalyst-gate.test.sh`（0 失败）。

- [ ] **Step 4: 落地中文非程序员验收清单并检查行长**

由 spec §6 创建 `docs/superpowers/acceptance/2026-11-27-drawing-tools-p1c-4-trendline.md`，包含已知设计限制与 14 条实机待勾选项。验证行长：`awk 'length > 1500 {print NR, length}' docs/superpowers/acceptance/2026-11-27-drawing-tools-p1c-4-trendline.md`。

- [ ] **Step 5: 提交 Task 6 并准备 Pre-PR 全分支对抗评审（Gate 3）**

```bash
git add .github/scripts/ docs/superpowers/acceptance/2026-11-27-drawing-tools-p1c-4-trendline.md
git commit -m "chore(drawing): sync Catalyst baselines and add P1c-4 acceptance checklist"
```

---

## Self-Review

1. **Spec 覆盖（D145–D156、§4 #1–#21、N1–N10、Q-series、G1–G5、§5.4 变异）**：
   - D145 / Q12 / Q16：Tasks 1, 2, 3；
   - D146 / N7：Task 1；
   - D147 / N1–N6 / D106：Tasks 2, 4；N10：Task 1；
   - D148 / Q8 / Q14 / Q15：Tasks 1, 5；
   - D149 / Q17 / Q18（全 9 档）：Tasks 1, 3；
   - D150 / Q10：Task 3；
   - D151 / T-UI：Tasks 3, 5；
   - D152 / Q21 / Q23 / Q24 / T-Drag：Tasks 2, 3；
   - D153（零迁移）：Global Constraints + Task 1 回归；
   - D154（§4 #1–#21）：#1/#2/#3/#4(T2)/#5/#14/#16/#17/#18/#19/#20/#21 → Task 1，#4(T1f)/#6 → Task 2，#9/#10 → Task 3，#8/#12 → Task 4，#7/#11/#13/#15 → Task 5；
   - D155（G1–G5 & 15 变异）& D156（三绿门 / 基线四同步 / 中文验收单）：Tasks 1–6。无遗漏。
2. **Step 粒度扫描**：无 "TBD" / "handle edge cases" 空泛表述，也未抄录完整长函数体；关键算法、签名与精确断言值全部落位。
3. **跨任务签名一致性**：`DrawingToolRegistry.tools`、`TrendLineTool.clipSegmentPoints` / `visibleSegment`、`DrawingDefaultStyle.sanitized()`、`DrawingStyleAvailability.uiLineSubTypeEnabled` / `uiLabelModeEnabled` / `hasAnyEnabledLabelMode`、`DrawingPendingGeometry.Segment` / `Elements` / `elements`、`DrawingEditRouter.isDrawingVisible` / `panelToolType` / `selectOrToggleTool`、`KLineRenderState.pendingAnchors` / `pendingStyle`、`DrawingStyleParams(..., toolType:)`、`DrawingTypeOverlay(activeTool:isDrawMode:onSelectTool:onTogglePosition:)` 在相邻任务 `Consumes`/`Produces` 中逐字符对齐。
4. **Review Focus 落地核对**：5 条风险分别在 Task 1（Liang-Barsky 退化/边界）、Tasks 1 & 3（中立解码与 `hasAnyEnabledLabelMode` 投影隔离）、Tasks 2 & 4（`.segment`-only pending 与清丢）、Tasks 1–4（Q24 原下标与 `.horizontal` 标签边界）、Tasks 3 & 5（双图标 3 态 `accessibilityValue` 与撤销栈保留）有显式测试钉死。
5. **篇幅与行长比例**：实测 460 行 vs spec 440 行，篇幅与 spec 相当、无长函数抄录，单行均远低于 1500 字符。
