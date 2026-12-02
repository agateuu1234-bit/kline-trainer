# P1c Slice 6：折线 `PolylineTool` + 临时 4 键 + 锚点级撤销 + 节点选中态 + 删单节点 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 在 P1c-4/P1c-5 建立的多锚、节点渲染、节点拖动与样式泛化地基之上，在分支 `drawing/p1c-6-polyline` 交付不定锚 `PolylineTool`（N ≥ 2）、画制中临时 4 键底栏与独立锚点级撤销栈、节点选中态（Q20 同色系靶标）、折线删单节点三选一弹窗与主撤销栈原下标恢复，填满 P1 5 工具骨架并完成 P1c-6-N1–N12 / N9b / Q14 / Q20 / Q21 / §8 三组举证与三项 iOS 验证门。

**Architecture:** 无 UIKit 依赖的 CoreGraphics 层新增 `PolylineTool`（`visibleSegments` 唯一驱动 `render` / `hitTest` / `isVisible`，D131）；`DefaultDrawingInputController.shouldCommit` 通过 `requiredAnchors.lowerBound == upperBound` 区分固定锚与不定锚工具；第二套锚点级撤销栈（`isPolylineDraftActive` + `pendingRedoAnchors`）与节点选中态（`selectedNodeIndex`）落于 `DrawingSession` 瞬态容器并经 `DrawingEditRouter` 暴露 host 可测谓词/动作，与主撤销栈 `TrainingEngine.drawingUndoEntry` 严格隔离；引擎侧新增 `TrainingEngine.removeDrawingAnchor(id:anchorIndex:)`（≥3 锚硬门，入 `.replaced` 撤销记录），UI 侧新增 `PolylineDraftBottomBar`（同钉 `BottomBarMetrics.height`）与删折线三选一弹窗。

**Tech Stack:** Swift 6 (`swift-testing` / XCTest)、CoreGraphics、SwiftUI/UIKit（`#if canImport(UIKit)` + Mac Catalyst 门）、SQLite (`KlineTrainerPersistence`)。

**Spec:** [`docs/superpowers/specs/2026-12-02-drawing-tools-P1c-6-polyline-design.md`](../specs/2026-12-02-drawing-tools-P1c-6-polyline-design.md)（commit `9ab61085`，决策 D157–D165；已通过 L2 Spec Review）

**Plan Review 记录（`review-routing` V1.7.1）：**
```text
Review: Plan Review / docs/superpowers/plans/2026-12-02-drawing-p1c-6-polyline.md
Tier: L2
Reviewer requested: omp / opencode-go / glm-5.3 / high
Runtime observed: provider=opencode-go, model=glm-5.3, stopReason=stop, effort=not independently observable
Reason: W3 必需 Plan Review 门；涵盖 6 个顺序 TDD Task、4 处登记与 24 项守卫/测试同步
Outcome: PASS（0 Critical/Major；3 Minor + 2 Suggestion 已全部合入下方 Task 1/2/4/5/6 步骤）
Rounds: 1 / 3 / 6
Failed invocations: 0
Fallback / escalation: none
Budget extensions: none
Unresolved blockers: none
```

## Global Constraints

- **并行隔离禁区（严禁触碰）**：`backend/**`、`docs/runbooks/**`、`ios/Contracts/Sources/KlineTrainerContracts/TrainingSet/DefaultTrainingSetReader.swift`、`PreviewTrainingSetReader.swift`、`DefaultZipExtractor.swift`、`DownloadAcceptanceRunner.swift`、`Models.swift` 中的 `CONTRACT_VERSION`。
- **契约与迁移不变**：`CONTRACT_VERSION` 维持 `"1.15"`，`PRAGMA user_version` 维持 `8`，零 DB 迁移；不改动 `m01-schema-versioning-contract.md`。
- **用户拍板决议（1A–5A，不可偏离）**：
  - Q4 = 1A：连点 `[回退]` 到 0 锚停在 4 键态（`[回退]` 与 `[完成划线]` 置灰，`[前进]` 亮起可恢复第 1 锚，`[取消划线]` 可用），保留 `pendingAnchorPanel`。
  - Q5 = 2A：`< 2` 锚时 `[完成划线]` 置灰且路由层 fail-closed 返回 `false` 并保留第 1 锚；`≥ 2` 锚全重合/不可见走 `isDrawingVisible` fail-closed 拒交并收尾。
  - N9 = 3A：`anchors.count <= 2` 拒绝删单节点（引擎与路由双道 fail-closed），UI 退化为普通二选一「确定删除划线？」。
  - Q20 = 4A：节点选中态仅对 `.select` + `.polyline` 生效；视觉为实心圆外留 `2pt` 间隙画 `1.5pt` 宽同色系 ink（`DrawingNodeRenderer.inkRGBA`，日纯黑/夜纯白）同心环；**严禁复活 `selectionRGBA` 或线变蓝（D108）**。
  - 5A：选「折线」图标维持常规 5 键，落第 1 锚后切换 4 键并临时隐藏浮层样式面板（经 `syncPanelShields()` 清盾），退出 4 键态恢复原 `typeRowExpanded` 与重收敛盾。
- **D106 / D131 / D150 / G5 / G5b / Q14**：无橡皮筋预览；`render` / `hitTest` / `isVisible` 严格共用 `visibleSegments`；`DrawingLabelLayout` 保持 `.horizontal` 专属；`PolylineTool` 复用 `HorizontalLineTool.lineWidth` 与 `dashPattern`；`styleRules[.polyline]` 必须为 `renderableLineSubType: { _ in true }`、`uiLineSubTypeEnabled: { _ in false }`、`labelModeEnabled: { _, _ in false }`。
- **四集等价不变量**：`DrawingToolType.implemented == Set(DrawingToolRegistry.tools.keys) == DrawingStyleAvailability.toolsWithStyleMatrix == DrawingNodeGeometry.toolsWithNodes == [.horizontal, .trend, .channel, .rect, .polyline]`。
- **`@Observable` 重建纪律**：`DrawingSession` 新增存储属性后跑 `swift test` 前必须先执行 `rm -rf ios/Contracts/.build` 防增量内存布局错位 SIGSEGV。
- **Catalyst 基线同步**：新增 UIKit-gated 测试或总用例数变化超 `±30` 时，必须用 `python3 .github/scripts/uikit-expected-tests.py` 更新 `.github/scripts/catalyst-uikit-baseline.txt`，并同步 `catalyst-total-baseline.txt`、`fixtures/pass-main-current.log`、`fixtures/all-passed.tests.json` 与 `catalyst-gate.test.sh`。

## Review Focus

1. **0 锚回退后切周期防复活旧周期锚点（`TrainingEngine.restoreDrawingSessionAfterPeriodChange`）**：落第 1 锚 → `[回退]` 退至 0 锚 → 竖滑切周期，必须同时清空 `pendingRedoAnchors` 与 `isPolylineDraftActive`（否则切周期后点 `[前进]` 会把旧周期锚点拉回新周期，Task 3 测试 **P1c-6-N12** 覆盖）。
2. **删单节点退化幽灵线守卫（`DrawingEditRouter.deleteSelectedNode`）**：3 锚退化折线 `[A, B, A]` 选中 `B` 删点会变成 `[A, A]` 零长度不可见线；因 `removeDrawingAnchor` 无 `mapper`，必须在路由内构造候选对象校验 `isDrawingVisible(candidate, mapper:)` 后才放行（Task 4 测试 **P1c-6-N9b** 覆盖）。
3. **5A 浮层样式面板隐藏时的盾清理与重收敛（`TrainingView` + `ChartPanelsContainer`）**：进 4 键态后若未走 `syncPanelShields()` 清盾，原面板区域会留死区挡住第 2+ 锚落点；退出 4 键态时必须重回 `.pending` 并经 `ChartPanelsContainer` 布局收敛，且新 `.onChange` 必须置于 `stylePanelPosition` 与 `engine.tick.globalTickIndex` 之间不稀释既有守卫切片（Task 5 `DrawingTapHitShieldTests` 行为测试与 `DrawingStylePanelSourceGuardTests` 覆盖）。
4. **两套撤销栈隔离与底栏守卫按 struct 切分（`DrawingSession` vs `TrainingEngine` / `DrawingModeBar.swift`）**：画制中 `[回退]`/`[前进]`/`[取消]` 绝不修改 `drawingUndoEntry` 或 `drawingsRevision`；`DrawingInteractionUISourceGuardTests` 必须按 struct 体分别切片计 `DrawingBottomBar`（5 键）与 `PolylineDraftBottomBar`（4 键），严禁改成全文件合并计数（Task 3 **P1c-6-N2** 与 Task 5 守卫覆盖）。
5. **节点选中态与拖动/出屏原下标交互（`DrawingSession` / `DrawingNodeGeometry` / `DrawingNodeRenderer`）**：选中态混合在屏/出屏折线 `[offscreenA0, onscreenA1, onscreenA2]` 时命中与删点必须使用原 `anchors` 下标；`beginNodeDrag` 与非节点线段点击必须清 `selectedNodeIndex`；Q20 像素级验证红线保红且靶环零蓝色通道（Task 4 **P1c-6-N10 / Q20 / Q21** 覆盖）。

---

### Task 1：`PolylineTool` 纯几何、渲染、命中与不定锚提交判据（TDD）

**Files:**
- Create: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/PolylineTool.swift`
- Create: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/PolylineToolTests.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DefaultDrawingInputController.swift:38-45`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DefaultDrawingInputControllerTests.swift:119-135`

**Interfaces:**
- Consumes: `DrawingTool`, `TrendLineTool.clipSegmentPoints(p1:p2:subType:frame:)`, `TrendLineTool.distanceFromPoint(_:toSegmentStart:end:)`, `HorizontalLineTool.lineWidth(forThickness:)`, `HorizontalLineTool.dashPattern(for:)`, `DrawingColorResolver.resolve(_:scheme:)`, `CoordinateMapper`, `DrawingToolRegistry.tools`.
- Produces:
  - `@MainActor public struct PolylineTool: DrawingTool`（`type == .polyline`, `requiredAnchors == 2...Int.max`, `nonisolated static func visibleSegments(for drawing: DrawingObject, mapper: CoordinateMapper) -> [(start: CGPoint, end: CGPoint)]?`）
  - `DefaultDrawingInputController.shouldCommit(current:tool:)`：固定锚（`lowerBound == upperBound`）沿用达标自动提交，不定锚（`lowerBound < upperBound`）恒返 `false`。

- [ ] **Step 1: 编写失败单测 `PolylineToolTests.swift` 与更新 `DefaultDrawingInputControllerTests.swift`**

在 `PolylineToolTests.swift` 覆盖：
- `visibleSegments`：N = 2 / 3 / 5 锚各自裁剪并产出对应段数；折线在 `.straight` / `.ray` / `.segment` 下产出完全相同的有限折线段（不延伸）；某锚点 `candleIndex` 溢出或价位 `NaN` 时仅该无效锚相邻段跳过、其余有效相邻段仍保留；部分点在视口外时，穿越主图的段按 `.segment` 正确裁剪、完全在视口外的段省略。
- `hitTest` 与 `isVisible`：命中第 1 段、第 2 段、末段 `<= 8pt` 均返回 `true`；距所有段 `> 8pt` 与折线段端点外侧延长线上均返回 `false`。
- 退化 fail-closed：`anchors.count < 2`、全锚坐标重合、全部段都在视口外、空 `mainChartFrame` 时 `visibleSegments == nil`、`isVisible == false`、`hitTest == false`。
- `render`（bitmap `CGContext` 像素校验）：红色 3 锚折线（`isSelected: false` 与 `isSelected: true`）均绘出红色多段线素且 `isSelected: true` 绝不变蓝（D108 / Q20）；暗黑模式下 `.black` token 绘出纯白像素。

在 `DefaultDrawingInputControllerTests.swift` 更新/补充：
- 保持原有 `.horizontal`（1 锚 `true`）、`.trend`/`.rect`（1 锚 `false`/2 锚 `true`）、`.channel`（2 锚 `false`/3 锚 `true`）及当前尚未入表的 `.polyline`（`false`）断言，并新增 `PolylineTool().requiredAnchors == 2...Int.max`（`lowerBound < upperBound`）断言；待 Task 2 将 `.polyline` 入表后，在 Task 2 Step 1 把未实现桩切至 `.golden` 并验证已注册 `.polyline` 在 2/3/5 锚下 `shouldCommit == false`。

- [ ] **Step 2: 运行定向 `swift test` 验证红灯**

Run: `TMPDIR=/tmp CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache swift test --disable-sandbox --package-path ios/Contracts --filter "PolylineToolTests"`
Expected: FAIL（`PolylineTool` 尚未定义）。

- [ ] **Step 3: 实现 `PolylineTool.swift` 并更新 `DefaultDrawingInputController.swift`**

1. `PolylineTool.swift`（仅 `import CoreGraphics`）：
   - 实现 `type == .polyline`、`requiredAnchors == 2...Int.max`、`hitTolerance: CGFloat = 8`。
   - `visibleSegments(for:mapper:)`：检查 `anchors.count >= 2` 与 `frame.width > 0 && frame.height > 0`；逐锚用 `subtractingReportingOverflow(startIdx)` + `isFinite` 映射为 `[CGPoint?]`；对相邻非 `nil` 点对调用 `TrendLineTool.clipSegmentPoints(p1: p1, p2: p2, subType: .segment, frame: frame)` 收集结果；`segments.isEmpty` 则返回 `nil`。
   - `render`：`_ = isSelected`；逐段描边（`DrawingColorResolver.resolve`、`HorizontalLineTool.lineWidth`、`HorizontalLineTool.dashPattern`）。
   - `hitTest` / `isVisible`：严格复用 `Self.visibleSegments(for: drawing, mapper: mapper)`。
2. `DefaultDrawingInputController.swift`：
   - 在 `shouldCommit` 中增加 `guard impl.requiredAnchors.lowerBound == impl.requiredAnchors.upperBound else { return false }`，保留 `DrawingToolRegistry.tools[` 单一真相（Q12 / G1）。

- [ ] **Step 4: 运行定向 `swift test` 验证转绿**

Run: `TMPDIR=/tmp CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache swift test --disable-sandbox --package-path ios/Contracts --filter "PolylineToolTests|DefaultDrawingInputControllerTests"`
Expected: PASS（0 failures）。

- [ ] **Step 5: 提交 Task 1**

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/Drawing/PolylineTool.swift \
  ios/Contracts/Sources/KlineTrainerContracts/Drawing/DefaultDrawingInputController.swift \
  ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/PolylineToolTests.swift \
  ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DefaultDrawingInputControllerTests.swift
git commit -m "feat(drawing): add PolylineTool geometry/render/hitTest and open-ended anchor commit rule"
```

---

### Task 2：四处登记扩为 5 工具、`DrawingTypeOverlay` 第 5 图标与既有测试桩迁移（D158）

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingToolRegistry.swift:10-16`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Models/Models.swift:44-47`（⚠️ 仅改 `implemented`，严禁改 `CONTRACT_VERSION`）
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingStyleAvailability.swift:1-96`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingNodeGeometry.swift:29-34`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/DrawingTypeOverlay.swift:1-90`
- Modify: spec §3 行 1–16 所列全部既有测试文件（`DrawingToolTypeCaseIterableTests.swift`、`DrawingUndoStackTests.swift`、`DrawingToolStyleMatrixTests.swift`、`DrawingObjectStyleEditTests.swift`、`DrawingNodeGeometryTests.swift`、`DrawingDefaultStyleSanitizeTests.swift`、`DrawingEditDurabilityGateTests.swift`、`DrawingEditRouterTests.swift`、`NodeDragPreconditionsTests.swift`、`UpdateDrawingAnchorTests.swift`、`DefaultDrawingInputControllerTests.swift`、`TrendLineEditRouterTests.swift`、`DrawingLabelLayoutTests.swift`、`TrainingEngineDrawingSessionTests.swift`、`ChartContainerViewDrawingSessionTests.swift`、`KLineViewCompileTests.swift`）

**Interfaces:**
- Consumes: `PolylineTool`
- Produces:
  - `DrawingToolRegistry.tools`、`DrawingToolType.implemented`、`DrawingStyleAvailability.styleRules`、`DrawingNodeGeometry.toolsWithNodes` 均等于 `[.horizontal, .trend, .channel, .rect, .polyline]`
  - `DrawingStyleAvailability.styleRules[.polyline]`：`renderableLineSubType: { _ in true }`, `uiLineSubTypeEnabled: { _ in false }`, `labelModeEnabled: { _, _ in false }`（Q14）
  - `DrawingTypeOverlay` 渲染 `[.horizontal, .trend, .channel, .rect, .polyline]`，`.polyline` 使用 `Canvas` 折线图标与 `.accessibilityLabel("折线")`

- [ ] **Step 1: 同步更新 spec §3 行 1–16 既有测试与桩迁移（`.polyline` → `.golden`）**

1. 将以下测试中把 `.polyline` 当作「未实现 / 表外工具」的桩全部替换为 `.golden`（保留 `DrawingToolTypeCaseIterableTests` 全枚举列表等本来就列全 13 case 的测试）：
   - `DrawingUndoStackTests.swift`、 `DrawingObjectStyleEditTests.swift`、 `DrawingNodeGeometryTests.swift`、 `DrawingDefaultStyleSanitizeTests.swift`、 `DrawingEditDurabilityGateTests.swift`、 `DrawingEditRouterTests.swift`、 `NodeDragPreconditionsTests.swift`、 `UpdateDrawingAnchorTests.swift`、 `TrendLineEditRouterTests.swift`、 `TrainingEngineDrawingSessionTests.swift`、 `ChartContainerViewDrawingSessionTests.swift`（`:81-113` 两处用 `.golden` 模拟未实现占位工具）。
2. 更新四集与矩阵/编译/标签断言：
   - `DrawingToolTypeCaseIterableTests.swift`: `implemented == [.horizontal, .trend, .channel, .rect, .polyline]`；
   - `DrawingToolStyleMatrixTests.swift`: 表内 5 工具、表外 8 工具（`8*3 == 24`、`8*12 == 96`），补充 `.polyline` 全格验证（`renderableLineSubType` 全 `true`、`uiLineSubTypeEnabled` 全 `false`、`labelModeEnabled` 12 格全 `false`、`hasAnyEnabledLabelMode(.polyline) == false`）；
   - `DrawingNodeGeometryTests.swift`: `toolsWithNodes == [.horizontal, .trend, .channel, .rect, .polyline]`；
   - `DefaultDrawingInputControllerTests.swift`: `.polyline` 在 2/3/5 锚下 `shouldCommit == false`，未实现 `.golden` 恒 `false`；
   - `DrawingLabelLayoutTests.swift`: `.polyline` 配 `.left/.right/.show` 时 `labelContent == nil`；
   - `KLineViewCompileTests.swift`: `.polyline` 已在 `KLineView.drawingTools` 注册，未实现 `.golden` 为 `nil`；
   - `DrawingEditDurabilityGateTests.swift` L8：`.polyline` 可命中、`.golden` 不命中。

- [ ] **Step 2: 运行受影响测试确认红灯**

Run: `TMPDIR=/tmp CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache swift test --disable-sandbox --package-path ios/Contracts --filter "DrawingToolTypeCaseIterableTests|DrawingToolStyleMatrixTests|DrawingNodeGeometryTests|DefaultDrawingInputControllerTests|TrendLineEditRouterTests|DrawingLabelLayoutTests|KLineViewCompileTests|DrawingEditDurabilityGateTests|DrawingDefaultStyleSanitizeTests"`
Expected: FAIL（四处登记尚未接入 `.polyline`）。

- [ ] **Step 3: 扩展四处登记与 `DrawingTypeOverlay.swift`**

1. `DrawingToolRegistry.swift` 加入 `.polyline: PolylineTool()`；
2. `Models.swift`：`implemented = [.horizontal, .trend, .channel, .rect, .polyline]`（确认 `git diff` 未碰 `CONTRACT_VERSION`）；
3. `DrawingStyleAvailability.swift`：`styleRules` 加入 `.polyline` 行（`renderableLineSubType: { _ in true }`, `uiLineSubTypeEnabled: { _ in false }`, `labelModeEnabled: { _, _ in false }`），更新头注及未注册示例注释为 `.golden`；
4. `DrawingNodeGeometry.swift`：`toolsWithNodes = [.horizontal, .trend, .channel, .rect, .polyline]`；
5. `DrawingTypeOverlay.swift`：数组扩为 `[DrawingToolType.horizontal, .trend, .channel, .rect, .polyline]`，新增 `.polyline` 分支用 `Canvas`（`16x16`）画三段折线与拐点，`.accessibilityLabel` 返回 `"折线"`，严禁出现 `activeDrawingTool` 标识符或破坏 `isLit` 三元式。

- [ ] **Step 4: 运行全量 host `swift test` 验证转绿**

Run: `TMPDIR=/tmp CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache swift test --disable-sandbox --package-path ios/Contracts`
Expected: PASS（0 failures，Swift Testing 与 XCTest 均绿）。

- [ ] **Step 5: 提交 Task 2**

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/Drawing/ \
  ios/Contracts/Sources/KlineTrainerContracts/Models/Models.swift \
  ios/Contracts/Sources/KlineTrainerContracts/UI/DrawingTypeOverlay.swift \
  ios/Contracts/Tests/
git commit -m "feat(drawing): register PolylineTool across 5-tool registry, style rules, nodes and type overlay"
```

---

### Task 3：锚点级独立撤销栈、折线草稿状态机与 `DrawingEditRouter` 草稿路由（TDD，D160 / D161.1）

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingSession.swift:159-329`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingEngine.swift:447-452`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingEditRouter.swift`
- Create: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/PolylineDraftRouterTests.swift`

**Interfaces:**
- Consumes: `DrawingSession`、`DrawingEditRouter.commitPendingAndSelect`、`TrainingEngine`、`DrawingPendingGeometry`、`DrawingStyleAvailability`。
- Produces:
  - `DrawingSession`（新增 `@Observable` 只读态 + `internal` mutator）：
    - `public private(set) var isPolylineDraftActive: Bool = false`
    - `public private(set) var pendingRedoAnchors: [DrawingAnchor] = []`
    - `internal func undoPendingAnchor() -> Bool`
    - `internal func redoPendingAnchor() -> Bool`
  - `DrawingEditRouter` 折线草稿静态接口：
    - `isPolylineDraftActive(engine: TrainingEngine) -> Bool`
    - `canFinishPolyline(engine: TrainingEngine) -> Bool`
    - `canUndoPolylineAnchor(engine: TrainingEngine) -> Bool`
    - `canRedoPolylineAnchor(engine: TrainingEngine) -> Bool`
    - `@discardableResult static func undoPolylineAnchor(engine: TrainingEngine) -> Bool`
    - `@discardableResult static func redoPolylineAnchor(engine: TrainingEngine) -> Bool`
    - `static func cancelPolylineDraft(engine: TrainingEngine)`
    - `@discardableResult static func finishPolylineDraft(engine: TrainingEngine) -> Bool`

- [ ] **Step 1: 编写失败单测 `PolylineDraftRouterTests.swift`**

覆盖并逐条自检反假绿：
- **P1c-6-N1（D106 逐点验证）**：`.polyline` 落第 1 锚 → `DrawingPendingGeometry.elements` 返回 `marks.count == 1, segments.count == 0`、`drawings.isEmpty`、`isPolylineDraftActive == true`；第 2 锚 → `marks.count == 2, segments.count == 1, drawings.isEmpty`；第 3 锚 → `marks.count == 3, segments.count == 2, drawings.isEmpty`。
- **P1c-6-N2（两套撤销栈严格隔离）**：先画水平线 `L0` 压入主栈 `.inserted(L0)` → 切 `.polyline` 落 3 锚 → `[回退]`×2 + `[前进]`×1 → 验证 `drawings == [L0]`、`drawingUndoEntryForTesting` 逐字段不变、`canUndoDrawing == true`、`canRedoDrawing == false`、`drawingsRevision` 未变；再 `finishPolylineDraft` 完成折线 `P1`（主栈变成 `.inserted(P1)`）→ 调 `DrawingEditRouter.undo` → 整条 `P1` 被撤出 `drawings` 且 `pendingRedoAnchors.isEmpty`、`isPolylineDraftActive == false`。
- **P1c-6-N3（Q4 = 1A 回退到 0 锚）**：落 2 锚 → 连点 `[回退]` 2 次 → `pendingAnchors.isEmpty`、`isPolylineDraftActive == true`、`canUndoPolylineAnchor == false`、`canFinishPolyline == false`、`canRedoPolylineAnchor == true`；再点 `[前进]` → 恢复第 1 锚且 `pendingAnchorPanel` 仍为原面板。
- **P1c-6-N4（再落新锚清空前进栈）**：落 3 锚 → `[回退]`×2（`pendingRedoAnchors.count == 2`）→ 再 `addAnchor(A_new)` → `pendingRedoAnchors.isEmpty`、`canRedoPolylineAnchor == false`、`redoPolylineAnchor` 返 `false`、`pendingAnchors == [A0, A_new]`。
- **P1c-6-N5（取消划线）**：已有 `L0` → `.polyline` 落 2 锚 → `[回退]`×1（`pendingRedoAnchors` 非空）→ `cancelPolylineDraft` → `pendingAnchors.isEmpty`、`pendingRedoAnchors.isEmpty`、`isPolylineDraftActive == false`、`drawings == [L0]`、`drawingModeActive == true`、`activeDrawingTool == .polyline`。
- **P1c-6-N6（Q5 = 2A 完成最小锚数）**：0 锚与 1 锚时 `canFinishPolyline == false`、`finishPolylineDraft` 返 `false`、`drawings` 不变、1 锚原样保留且仍 `isPolylineDraftActive == true`；2 锚完全重合时 `finishPolylineDraft` 走 `isDrawingVisible == false` fail-closed 返 `false`、清 pending 退出 4 键态且 `drawings` 无幽灵线；有效 3 锚完成后 `drawings` +1、自动选中新折线（`selectedDrawingID == new.id`）、`isPolylineDraftActive == false`。
- **P1c-6-N11（4 条退出路径清 4 键）**：`isPolylineDraftActive == true` 时分别测 `endDrawingSessionIfActive()`（退出画线/切交易）、`selectOrToggleTool(.horizontal)`（换工具）、`selectOrToggleTool(.polyline)`（切 `.select`）、跨面板落锚，均保证 `isPolylineDraftActive == false`、`pendingAnchors.isEmpty`、`pendingRedoAnchors.isEmpty`。
- **P1c-6-N12 同周期不变量（`engineMultiPeriod()` + `.toSmaller`）**：`.polyline` 落 1 锚切周期 → `upperPanel.period` 真从 `.m60` 切至 `.m15`、`pendingAnchors.isEmpty`、`isPolylineDraftActive == false`；再测「落 1 锚 → `[回退]` 退到 0 锚 → 切周期」→ `pendingRedoAnchors.isEmpty`、`isPolylineDraftActive == false`、调用 `redoPolylineAnchor` 返 `false`（绝不复活旧周期锚）。
- **Q14 双半测试**：`defaultStyle.lineSubType` 分别设 `.straight`/`.ray`/`.segment` 下完成 `.polyline` 均落库且按段渲染、`uiLineSubTypeEnabled(.polyline)` 3 档全 `false`、`uiLabelModeEnabled(.polyline)` 12 格全 `false`、改折线样式不污染规范 `defaultStyle.lineSubType` / `labelMode`。

- [ ] **Step 2: 运行定向 `swift test` 验证红灯**

Run: `TMPDIR=/tmp CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache swift test --disable-sandbox --package-path ios/Contracts --filter "PolylineDraftRouterTests"`
Expected: FAIL（`isPolylineDraftActive` / `undoPolylineAnchor` 等尚未定义）。

- [ ] **Step 3: 实现 `DrawingSession.swift`、`TrainingEngine.swift` 与 `DrawingEditRouter.swift` 草稿机制**

1. `DrawingSession.swift`：
   - 新增 `public private(set) var isPolylineDraftActive: Bool = false` 与 `public private(set) var pendingRedoAnchors: [DrawingAnchor] = []`；
   - 更新 `addAnchor(_:panel:)`（清空 `pendingRedoAnchors`，`activeDrawingTool == .polyline` 置 `isPolylineDraftActive = true`）；
   - 新增 `internal func undoPendingAnchor() -> Bool` 与 `internal func redoPendingAnchor() -> Bool`（均不改 `isPolylineDraftActive` 与 `pendingAnchorPanel`）；
   - 更新 `discardPendingAnchors()` 一并清空 `pendingRedoAnchors = []` 与 `isPolylineDraftActive = false`。
2. `TrainingEngine.swift`（`:449`）：
   - `restoreDrawingSessionAfterPeriodChange()` 改为 `if !drawingSession.pendingAnchors.isEmpty || drawingSession.isPolylineDraftActive { drawingSession.discardPendingAnchors() }`。
3. `DrawingEditRouter.swift`：
   - 新增 `isPolylineDraftActive`、`canFinishPolyline`、`canUndoPolylineAnchor`、`canRedoPolylineAnchor`、`undoPolylineAnchor`、`redoPolylineAnchor`、`cancelPolylineDraft`、`finishPolylineDraft`（经 `commitPendingAndSelect` 并附上对 `viewportMapper(for:)` 偏离的承重注释）。

- [ ] **Step 4: 清缓存全量重建并运行 `swift test` 验证转绿**

Run:
```bash
rm -rf ios/Contracts/.build
TMPDIR=/tmp CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache swift test --disable-sandbox --package-path ios/Contracts --filter "PolylineDraftRouterTests"
TMPDIR=/tmp CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache swift test --disable-sandbox --package-path ios/Contracts
```
Expected: PASS（0 failures，无 SIGSEGV）。

- [ ] **Step 5: 提交 Task 3**

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingSession.swift \
  ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingEngine.swift \
  ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingEditRouter.swift \
  ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/PolylineDraftRouterTests.swift
git commit -m "feat(drawing): add polyline draft state machine, isolated anchor undo stack and draft router"
```

---

### Task 4：节点选中态、折线删单节点引擎 API 与渲染/命中接线（TDD，D162 / D163.1–2 / D164）

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingSession.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingEngine.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingEditRouter.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingNodeRenderer.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/KLineRenderState.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/RenderStateBuilder.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/KLineView+Drawing.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/KLineView.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/ChartContainerView.swift:196-210, 390-425`
- Create: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/PolylineNodeDeleteTests.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingUndoSourceGuardTests.swift:291-317`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingAutoSelectSourceGuardTests.swift:67-96`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingSessionSourceGuardTests.swift:112-197`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingNodeRendererTests.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingNodeGeometryTests.swift`

**Interfaces:**
- Consumes: `DrawingSession`, `DrawingNodeGeometry`, `DrawingToolRegistry`, `DrawingHitTester`, `DrawingEditRouter.editableIgnoringGeometry/selectionGeometryVisible/syncSelectionByState`.
- Produces:
  - `DrawingSession`: `public private(set) var selectedNodeIndex: Int? = nil`, `internal func setSelectedNodeIndex(_ index: Int?)`, `internal func clearSelectedNode()`
  - `TrainingEngine`: `@discardableResult func removeDrawingAnchor(id: DrawingID, anchorIndex: Int) -> Bool`
  - `DrawingEditRouter`: `handleSelectTap(at:panel:mapper:engine:)`, `shouldOfferSingleNodeDelete(engine:) -> Bool`, `canDeleteSelectedNode(engine:) -> Bool`, `@discardableResult static func deleteSelectedNode(engine:) -> Bool`
  - `DrawingNodeRenderer.draw(..., selectedNodeIndex: Int? = nil)`
  - `KLineRenderState.selectedNodeIndex: Int?`（默认 `nil`）

- [ ] **Step 1: 编写失败单测与更新对应守卫**

1. 新建 `PolylineNodeDeleteTests.swift`：
   - **P1c-6-N7（删单节点重连）**：5 锚折线选中节点 `2` → `shouldOfferSingleNodeDelete == true` → `deleteSelectedNode` 返 `true` → `anchors == [A0, A1, A3, A4]`（4 节点 3 段），`A1–A3` 中点 `hitTest == true`，原 `A2` 离新线 `> 8pt` 处 `hitTest == false`，`selectedNodeIndex == nil`。
   - **P1c-6-N8（主撤销栈按原下标恢复）**：接 N7 调 `DrawingEditRouter.undo` → `anchors == [A0, A1, A2, A3, A4]`（逐索引相等，非末尾追加）；`redo` → `[A0, A1, A3, A4]`；且两次均 `selectedNodeIndex == nil`。
   - **P1c-6-N9（2 节点拒删单点，3A）**：2 锚折线选中节点 0 时 `shouldOfferSingleNodeDelete == false`、`canDeleteSelectedNode == false`、`removeDrawingAnchor` 返 `false`、`anchors.count == 2`；3 锚删 1 点成 2 锚后再次删点被拒；走 `deleteSelected` 可删整条并经 `undo` 恢复。
   - **P1c-6-N9b（防删点退化幽灵线 `[A, B, A]`）**：构造 3 锚 `[A, B, A]`（首尾同 `candleIndex`/`price`、`B != A`），选中 `B`（`selectedNodeIndex == 1`）后调 `deleteSelectedNode` → 返 `false`、`drawings[0].anchors == [A, B, A]`、`drawingsRevision` 不变（另配对比：仅删掉 `isDrawingVisible` 守卫时无 mapper 的 `removeDrawingAnchor` 会放行 `[A, A]`，锁定反假绿）。
   - **P1c-6-N10（未选中节点 / 点线段 / `beginNodeDrag` 清 `selectedNodeIndex`）**：① 初选折线时 `selectedNodeIndex == nil`、`shouldOfferSingleNodeDelete == false`；② 点中节点 `2` → `selectedNodeIndex == 2` → 再点同一折线非节点线段 → `selectedNodeIndex == nil`（线仍选中）→ `shouldOfferSingleNodeDelete == false`；③ 选中节点 `2` 后调用 `beginNodeDrag` → `selectedNodeIndex == nil`。
   - **节点优先命中与跨工具隔离**：`.trend`/`.channel`/`.rect`/`.horizontal` 点击节点后走 `handleSelectTap`，`selectedNodeIndex` 恒 `nil`；折线拖动任一节点只更新目标锚，2 锚折线拖到重合 `producesRealNode == false`。
2. `DrawingNodeGeometryTests.swift`（**Q21**）：
   - 3/5 锚 `.polyline` `marks` 逐个等于 `indexToX`/`priceToY`；两节点相距 4pt 时靠近谁命中谁、等距取小下标；`[offscreenA0, onscreenA1, onscreenA2]` 混合折线点击 `A1` 返回原下标 `1`（非 `0`）。
3. `DrawingNodeRendererTests.swift`（**Q20**）：
   - 新增像素断言：渲染 `[.real(index: 0, at: p0), .real(index: 1, at: p1)]` 配 `selectedNodeIndex: 1`，检查 `p1` 实心圆外 `2pt` 间隙外侧（`radius + 2.75pt`）有纯黑（夜间纯白）像素、蓝色通道不溢出（无蓝色环），而未选中的 `p0` 外环位置无墨；另对整条红色折线 + 选中节点 `1` 验证线段像素保持红色。
4. 同步守卫预期：
   - `DrawingUndoSourceGuardTests.swift`：U-G4 表加入 `"removeDrawingAnchor": 1`，总数 `11 → 12`。
   - `DrawingAutoSelectSourceGuardTests.swift`：G5 `setSelection(id:` 唯一调用点更新为 `"Drawing/DrawingEditRouter.swift"`。
   - `DrawingSessionSourceGuardTests.swift`：mutator 清单加入 `undoPendingAnchor(`、`redoPendingAnchor(`、`setSelectedNodeIndex(`、`clearSelectedNode(`；G5 订阅读取列表在 `guard bounds.width > 0` 之前追加 `isPolylineDraftActive` 与 `selectedNodeIndex`。

- [ ] **Step 2: 运行定向 `swift test` 验证红灯**

Run: `TMPDIR=/tmp CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache swift test --disable-sandbox --package-path ios/Contracts --filter "PolylineNodeDeleteTests|DrawingNodeRendererTests|DrawingNodeGeometryTests|DrawingUndoSourceGuardTests|DrawingAutoSelectSourceGuardTests|DrawingSessionSourceGuardTests"`
Expected: FAIL（`selectedNodeIndex` / `removeDrawingAnchor` 及新守卫断言尚未实现）。

- [ ] **Step 3: 实现节点选中态、删单节点引擎/路由与渲染接线**

1. `DrawingSession.swift`：加入 `public private(set) var selectedNodeIndex: Int? = nil`、`setSelectedNodeIndex(_:)`、`clearSelectedNode()`；在 `assignSelection`、`clearSelection`、`beginNodeDrag` 内清空 `selectedNodeIndex = nil`。
2. `TrainingEngine.swift`：实现 `internal func removeDrawingAnchor(id: DrawingID, anchorIndex: Int) -> Bool`（门 ⓪–④含 `anchors.count >= 3`、显式 `period: old.period`、`.replaced` 撤销 delta、`drawingsRevision += 1`）。
3. `DrawingEditRouter.swift`：实现 `handleSelectTap`、`shouldOfferSingleNodeDelete`、`canDeleteSelectedNode`、`deleteSelectedNode`（含候选 `isDrawingVisible` 退化防线与成功后 `clearSelectedNode()`）；强化 `syncSelectionByState` 校验节点下标；`undo` / `redo` 后调 `clearSelectedNode()`。
4. `DrawingNodeRenderer.swift`：新增尾参 `selectedNodeIndex: Int? = nil`；若 `.real(idx, p)` 匹配 `selectedNodeIndex`，在实心圆外留 `2pt` 间隙以同色系 `inkRGBA` 描边 `1.5pt` 圆环（受 `clip(to: frame)` 约束）。
5. `KLineRenderState.swift` / `RenderStateBuilder.swift` / `KLineView+Drawing.swift` / `KLineView.swift`：透传 `selectedNodeIndex`。
6. `ChartContainerView.swift`：`.select` 分支保留前置三态盾与 `flow.mode != .review` / `nodeDragInFlight` 门，内部委托 `DrawingEditRouter.handleSelectTap` 后立即 `rebuildRenderState`；在 `rebuildRenderState` 的 `guard bounds.width > 0` 之前读取 `_ = engine.drawingSession.selectedNodeIndex` 与 `_ = engine.drawingSession.isPolylineDraftActive`。

- [ ] **Step 4: 清缓存全量重建并运行 `swift test` 验证转绿**

Run:
```bash
rm -rf ios/Contracts/.build
TMPDIR=/tmp CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache swift test --disable-sandbox --package-path ios/Contracts
```
Expected: PASS（0 failures，Swift Testing 与 XCTest 均绿）。

- [ ] **Step 5: 提交 Task 4**

```bash
git add ios/Contracts/Sources/ ios/Contracts/Tests/
git commit -m "feat(drawing): add node selection state, single-node delete API/router and target ring render"
```

---

### Task 5：UI 接线（4 键底栏、5A 隐藏样式面板、三选一弹窗）、UI 守卫翻新、§8 三路径持久化与 UIKit 测试（TDD）

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/DrawingModeBar.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingView.swift:80, 153, 337-402, 460-476`
- Create: `ios/Contracts/Tests/KlineTrainerPersistenceTests/PolylinePersistenceRoundtripTests.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Render/DrawingInteractionUISourceGuardTests.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Render/DrawingStylePanelSourceGuardTests.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Render/TrainingViewShellSourceGuardTests.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Render/DrawingTapHitShieldTests.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Render/DrawingBottomBarHeightTests.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawDrawingsDispatchTests.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Render/ChartContainerViewDrawingSessionTests.swift`

**Interfaces:**
- Consumes: `DrawingEditRouter`（草稿 4 键谓词/动作、`shouldOfferSingleNodeDelete`、`deleteSelectedNode`、`deleteSelected`）、`BottomBarMetrics.height`、`PolylineTool`、`DrawingNodeRenderer`。
- Produces:
  - `PolylineDraftBottomBar`（`UI/DrawingModeBar.swift`，等宽 4 键 `[取消划线] [完成划线] [回退] [前进]`，绑定 `BottomBarMetrics.height`）
  - `TrainingView` 分流底栏、5A `stylePanelWillBeVisible` 四元合取 + `.onChange(of: engine.drawingSession.isPolylineDraftActive)`、删折线三选一 `.confirmationDialog("删除折线", ...)`
  - P1c-6-N12 持久化往返（N=2/3/7）、5A 盾行为测试、4 底栏等高与 UIKit 渲染端到端验证。

- [ ] **Step 1: 编写 `PolylinePersistenceRoundtripTests.swift` 并更新 UI 守卫与 UIKit 测试**

1. **`PolylinePersistenceRoundtripTests.swift`**（**P1c-6-N12 §8 第 1/3 组举证**）：
   - 构造 **N = 2、N = 3、N = 7** 三条折线（覆盖不同样式、锁定态、`.m60`/`.daily`）；
   - 分别经 `finalize`（`insertRecord` / `loadRecordBundle`）、`pending`（`pending_training` & `pending_replay`）、`review`（`appendReviewDrawing` / `saveWorking` / `commitSaved` / `loadArchive`）三条独立持久化路径存→读→深度相等往返，逐条断言 `anchors.count` 与每个锚的 `period / candleIndex / price` 及全部样式字段无损。
2. **UI 守卫精准翻新（spec §3 行 20–24）**：
   - `DrawingInteractionUISourceGuardTests.swift`：
     - 用 `extractBody`（仿 `DrawingTapHitShieldTests`）分别切片 `struct DrawingBottomBar: View {`（`Button` 恰 5，含原有 5 键检查）与 `struct PolylineDraftBottomBar: View {`（`Button` 恰 4，含 `"取消划线"`/`"完成划线"`/`"回退"`/`"前进"` 与 `.disabled(!finishEnabled)`/`.disabled(!undoEnabled)`/`.disabled(!redoEnabled)` 及 `BottomBarMetrics.height`），禁止全文件合并数；
     - 验证 `TrainingView` 内 `PolylineDraftBottomBar(` 接线到 `DrawingEditRouter` 的 7 个对应函数/谓词；
     - 更新 `deleteGoesThroughConfirmation`：`onDelete` 分流至 `confirmingDeletePolylineNode` 与 `confirmingDeleteDrawing`，`deleteSelected(` 恰 2 处、`deleteSelectedNode(` 恰 1 处，且验证 `"删除折线"` / `"删除选中节点"` / `"删除整条划线"` 文案存在；
     - 同步更新 `reviewCannotReachSelectMode`（`:74-75`）与 G4b 为精确匹配四元合取 `showsTradeButtons && isDrawingActive && typeRowExpanded && !DrawingEditRouter.isPolylineDraftActive(engine: engine)`。
   - `DrawingStylePanelSourceGuardTests.swift`：
     - `positionChain` 终点锚改为 `.onChange(of: engine.drawingSession.isPolylineDraftActive)`；
     - 追加第 4 条 `polylineDraftChain`（到 `.onChange(of: engine.tick.globalTickIndex)`），断言含 `syncPanelShields()` 且不含直接 `setStylePanelVisible(true)`。
   - `TrainingViewShellSourceGuardTests.swift`：
     - 放宽 `if isDrawingActive {` 检查窗口验证 `DrawingBottomBar(` 与 `PolylineDraftBottomBar(` 同在其内；
     - 验证 `PolylineDraftBottomBar` 与另三个底栏共钉 `BottomBarMetrics.height`。
   - `DrawingTapHitShieldTests.swift`：
     - `:139` 更新为四元合取，`:182` 追加 `.accessibilityLabel("折线")` 与 4 键文案校验；
     - 测试壳 `TrainingShellLayout` 等同步四元合取表达；
     - **新增 5A 行为测试**：经 `ChartPanelsContainer` 渲染进入折线（尚未落锚：`stylePanelVisible == true` → 有 `.rect` 盾）→ 落第 1 锚进入草稿态（`isPolylineDraftActive == true`、`stylePanelVisible == false` + `syncPanelShields` 口径 `clearAllShields()`）→ 断言 `session.shield.isEmpty` 且原盾区 tap 放行可落第 2 锚 → `finishPolylineDraft` 后退出草稿态（`setStylePanelVisible(true)` 回 `.pending` + `ChartPanelsContainer` 渲染收敛）→ 断言重新装上 `.rect` 盾。
3. **UIKit 渲染与高度测试**：
   - `DrawingBottomBarHeightTests.swift`：390pt 与 430pt 加入 `PolylineDraftBottomBar` 等高断言（`≤ 0.5pt`）。
   - `DrawDrawingsDispatchTests.swift`：新增 `PolylineTool` 亮/暗多段渲染像素测试、`DrawingNodeRenderer` 带 `selectedNodeIndex` 同心环测试、`DrawingTypeOverlay(activeTool: .polyline, ...)` 与 `PolylineDraftBottomBar(...)` 实例化校验（注意 `@Test` 显示名唯一，不重名）。
   - `ChartContainerViewDrawingSessionTests.swift`：新增端到端模拟 `.polyline` 逐点落 3 锚（不提交）→ `finishPolylineDraft` 提交并自动选中 → 切 `.select` 点节点选中 → 删单点重连 → ↩ 恢复。

- [ ] **Step 2: 运行 host 持久化与守卫测试确认红灯**

Run: `TMPDIR=/tmp CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache swift test --disable-sandbox --package-path ios/Contracts --filter "PolylinePersistenceRoundtripTests|DrawingInteractionUISourceGuardTests|DrawingStylePanelSourceGuardTests"`
Expected: `PolylinePersistenceRoundtripTests` PASS（持久化结构零迁移已通；若意外红灯则排查写入边界而非弱化断言），UI 源码守卫 FAIL（`PolylineDraftBottomBar` / `TrainingView` 尚未修改）。

- [ ] **Step 3: 实现 `DrawingModeBar.swift` 与 `TrainingView.swift`**

1. `DrawingModeBar.swift`：保持 `DrawingBottomBar` 不变，新增 `struct PolylineDraftBottomBar: View`（4 个等宽 `Button`，`.frame(maxWidth: .infinity)`，`.frame(height: BottomBarMetrics.height)`，`.background(.bar, ignoresSafeAreaEdges: .bottom)`，无业务逻辑）。
2. `TrainingView.swift`：
   - 新增 `@State private var confirmingDeletePolylineNode = false`；
   - 更新 `stylePanelWillBeVisible` 为 `showsTradeButtons && isDrawingActive && typeRowExpanded && !DrawingEditRouter.isPolylineDraftActive(engine: engine)`；
   - 在 `.onChange(of: stylePanelPosition)` 之后、`.onChange(of: engine.tick.globalTickIndex)` 之前精确插入：
     ```swift
     .onChange(of: engine.drawingSession.isPolylineDraftActive) { _, _ in
         syncPanelShields()
     }
     ```
   - 在 `if showsTradeButtons { if isDrawingActive { ... } }` 中分流 `PolylineDraftBottomBar` 与 `DrawingBottomBar`（`onDelete` 分流至 `confirmingDeletePolylineNode` / `confirmingDeleteDrawing`）；
   - 新增 `.confirmationDialog("删除折线", isPresented: $confirmingDeletePolylineNode, titleVisibility: .visible)` 三选一弹窗。

- [ ] **Step 4: 运行全量 host `swift test` 验证转绿**

Run: `TMPDIR=/tmp CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache swift test --disable-sandbox --package-path ios/Contracts`
Expected: PASS（0 failures，Swift Testing 与 XCTest 均绿）。

- [ ] **Step 5: 提交 Task 5**

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/UI/DrawingModeBar.swift \
  ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingView.swift \
  ios/Contracts/Tests/
git commit -m "feat(drawing): wire PolylineDraftBottomBar, 5A panel hide, 3-way node delete UI and N12 persistence"
```

---

### Task 6：三项 iOS 验证门、Catalyst 基线同步、L2 Pre-PR Review 与开 PR

**Files:**
- Modify: `.github/scripts/catalyst-uikit-baseline.txt`（由 `uikit-expected-tests.py` 重新生成）
- Modify: `.github/scripts/catalyst-total-baseline.txt`
- Modify: `.github/scripts/fixtures/pass-main-current.log`
- Modify: `.github/scripts/fixtures/all-passed.tests.json`
- Modify: `.github/scripts/catalyst-gate.test.sh`

- [ ] **Step 1: Host `swift test` 冷构建全绿检查**

Run:
```bash
rm -rf ios/Contracts/.build
TMPDIR=/tmp CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache swift test --disable-sandbox --package-path ios/Contracts
```
Expected: exit 0，Swift Testing 0 failures 且 XCTest `Executed N tests, with 0 failures`，零编译 `error:`。

- [ ] **Step 2: Mac Catalyst 冷构建 `xcodebuild test` 与基线同步**

1. 清理 `/tmp/catalyst-p1c6.xcresult`，使用独立 `mktemp -d` derivedDataPath 运行：
```bash
rm -rf /tmp/catalyst-p1c6.xcresult
CATALYST_DD=$(mktemp -d)
cd ios/Contracts && xcodebuild test \
  -scheme KlineTrainerContracts-Package \
  -destination 'platform=macOS,variant=Mac Catalyst' \
  -only-testing:KlineTrainerContractsTests \
  -derivedDataPath "$CATALYST_DD" \
  -resultBundlePath /tmp/catalyst-p1c6.xcresult 2>&1 | tee /tmp/catalyst-p1c6.log
```
2. 运行 `python3 .github/scripts/uikit-expected-tests.py > .github/scripts/catalyst-uikit-baseline.txt` 同步 UIKit-gated 测试列表；本片新增测试必超 `±30` 阈值，必须同步更新 `catalyst-total-baseline.txt`、`fixtures/pass-main-current.log`、`fixtures/all-passed.tests.json` 与 `catalyst-gate.test.sh`（参照 `git show f0bf121f -- .github/scripts/` 的结构）。
3. 验证两道闸门脚本：
```bash
bash .github/scripts/catalyst-gate.sh /tmp/catalyst-p1c6.log
bash .github/scripts/catalyst-gate.test.sh
```
Expected: 均 exit 0，输出 `GATE PASS` 与全部 `ok`。

- [ ] **Step 3: iOS App `build-for-running` 验证**

```bash
APP_DD=$(mktemp -d)
xcodebuild build \
  -project ios/KlineTrainer/KlineTrainer.xcodeproj \
  -scheme KlineTrainer \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath "$APP_DD" \
  CODE_SIGNING_ALLOWED=NO 2>&1 | tee /tmp/app-build-p1c6.log
grep -F "** BUILD SUCCEEDED **" /tmp/app-build-p1c6.log
```
Expected: exit 0，输出 `** BUILD SUCCEEDED **`。

- [ ] **Step 4: 检查并行隔离禁区并提交基线同步**

1. 运行 `git diff --name-only origin/main..HEAD` 验证零禁止路径（`backend/**`、`docs/runbooks/**`、`DefaultTrainingSetReader.swift`、`PreviewTrainingSetReader.swift`、`DefaultZipExtractor.swift`、`DownloadAcceptanceRunner.swift`、`CONTRACT_VERSION` 无变更）。
2. 提交 `.github/scripts/` 同步文件：
```bash
git add .github/scripts/
git commit -m "test(drawing): sync Catalyst baseline for P1c-6 UIKit tests"
```

- [ ] **Step 5: L2 Pre-PR Review（`review-routing` V1.7.1）与推送开 PR**

1. 使用 OMP 只读模式（`--no-tools --tools read,grep,glob`，临时 `/tmp/` `runtime_overlay` YAML）按 L2 候选顺序 `[go_glm53, codex_sol_medium, kimi_k31_pro_high]` 对 `origin/main..HEAD` 完整 diff 与三项验证实测输出发起独立 Pre-PR Review。
2. 若出现 Critical/Major 阻塞项，修复后重跑受影响验证门并复用同一评审者复审，直至 `PASS`。
3. 推送 `drawing/p1c-6-polyline` 并创建指向 `main` 的 PR，PR 描述附带 `review-routing` 最终 PASS 记录（含 reviewed commit SHA）与三项验证汇总。
