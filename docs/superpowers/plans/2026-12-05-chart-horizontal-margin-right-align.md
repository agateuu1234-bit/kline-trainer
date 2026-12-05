# B1 实施计划：K 线画布左右安全留白与少根数周期右对齐修复

- **目标**：在 `RenderStateBuilder` 与 `PinchZoomModel` 中统一注入左右对称安全留白（`horizontalPaddingSlotCount = 2`、`horizontalSafeMarginSteps = 1.5`、`candleStep = mainFrameWidth / CGFloat(target + 2)`、`horizontalMargin = 1.5 * candleStep`），并在已揭示根数 `currentIdx + 1 <= target` 时将最新揭示 K 线 `currentIdx` 默认锚定在右侧安全边线 `mainFrameWidth - horizontalMargin`（未发生/缺失历史自然留白在左侧），同时严守禁前窥（`minOffset = 0` 硬钳）、无假滚动死锁及所有下游统一经 `CoordinateMapper` 对齐。
- **架构摘要**：遵循设计规范的 `1A / 2A / 3A` 唯一坐标真相架构——不新增裁剪框、不改 `ChartPanelFrames.split`、`ChartViewport` 公开字段与 `CoordinateMapper` / `IndicatorMapper` / `DrawingNodeDrag` / `PanLinkage` 逻辑，仅由 `RenderStateBuilder` 统一输出新的 `candleStep`、`horizontalMargin` 与 `pixelShift`，`PinchZoomModel.rezoomOffset` 复用 `RenderStateBuilder.candleStep` 与 `RenderStateBuilder.horizontalMargin` 保持缩放焦点恒等。
- **技术栈**：Swift 6 / Swift Testing（`ios/Contracts`）、Mac Catalyst `xcodebuild test` + Catalyst Gate、iOS Simulator `xcodebuild build`。
- **设计规范**：[2026-12-05-chart-horizontal-margin-right-align-design.md](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/轨道B/docs/superpowers/specs/2026-12-05-chart-horizontal-margin-right-align-design.md)
- **分支**：`feat/chart-horizontal-margin-right-align`（基于 `origin/main` `94bcc643`）

---

## 全局约束与隔离禁区

1. **并行隔离（Track A / B2 / 跨模块禁触区）**：
   - ⛔ 严禁修改 `DrawingSession.swift`、`PolylineTool.swift`、`DrawingEditRouter.swift`、`DrawingModeBar.swift`。
   - ⛔ `RenderStateBuilder.swift` 仅允许修改顶部渲染常量与助手区（`~L11-15`）及视口几何段（`~L346-501`，且仅触碰 `GeometryCore`、`geometryCore`、`offsetBounds` 注释、`makeViewport` 四个符号，不改同区段的 `visibleCandleRange` / `roundTripEdge` / `offsetBounds(engine:)`），严禁触碰 `make` 装配中的草稿/节点选择段、`visibleDrawings`、`applyNodeDragOverride`、`applyTextEditProjection`、`makeNodelessDragPreview`。
   - ⛔ 严禁修改 `backend/**`、`Home*`、`Settings*`、`Analytics*`、`Settlement*`、`Models.swift`、`CONTRACT_VERSION`、SQLite 迁移、B2 指标或 D1。
2. **Catalyst 基线预算控制**：
   - `.github/scripts/catalyst-total-baseline.txt` 当前基线为 `2447`（允许偏差 `±30`，上限 `2477`）。本 PR 新增平台无关 `@Test` 数量控制在 **10~14 个聚焦测试**（通过内部多场景循环覆盖完整矩阵），确保 Catalyst 总数落在 `[2417, 2477]` 区间且 UIKit-gated 测试数量不变。
3. **测试更新纪律（零降级原则）**：
   - 更新 Spec §5 列举的旧金值断言时，必须保留原有边界/单边回弹/禁前窥/`1:1` round-trip 验证强度（尤其 `offsetBounds_minOffsetIsHardClampNotSpring` 与 `PanLinkage` 精确往返用例）。

---

## Review Focus（重点审视的 5 类高风险失效模式）

1. **`makeViewport` 分支顺序反转导致少根数拖飞**：`if startIndex == upperBound` 必须先于 `else if startIndex == 0` 判断；若反写，当 `upperBound == 0`（少根数/恰好 80 根）且传入 `offset > 0` 时会误入最老边 overscroll 分支，将右对齐 K 线向右推出右屏边。→ **钉死测试**：少根数/早 tick（`10 根`）在 `offset = -25 / 0 / +25 / +500` 全部维持同一 `pixelShift`。
2. **`offsetBounds` 缺失空数组前置守卫**：当 `candleCount == 0` 且 `currentIdx >= 80` 时，因 `baseStartIndex = currentIdx - (target - 1)` 为正，若缺少 `core.visibleCount > 0` 守卫会返回伪非零 `[0, maxOffset]`。→ **钉死测试**：`candleCount == 0` 搭配 `currentIdx = 0` 与 `currentIdx = 100` 均返回 `[0, 0]`。
3. **`baseStartIndex` 误用 `visibleCount` 而非 `target`**：若仍用 `currentIdx - (visibleCount - 1)`，少根数（`revealedCount < target`）时 `baseStartIndex` 恒为 `0`，无法导出右对齐空槽 `-baseStartIndex` 且会破坏 `79 -> 80 -> 81` 连续性。→ **钉死测试**：`1 / 10 / 79 / 80 / 81` 连续序列校验 `baseStartIndex`、`pixelShift` 与最新根横坐标零跳变。
4. **`PinchZoomModel.rezoomOffset` 公式漏扣 `newMargin` 或仍用 `W / N'`**：会导致自由滚动缩放时焦点偏移及 `N' == N` 在内段/最新边 pin/最老边 pin 不满足精确恒等。→ **钉死测试**：`PinchZoomModelTests` 针对三类起始状态做 `N' == N` 精确恒等校验，并校验 `10 根` 与 `30 根` `80 -> 20` 缩放行为。
5. **现有测试断言更新时意外弱化不变量**：如把 `offsetBounds_minOffsetIsHardClampNotSpring` 的硬钳语义删掉，或将 `PanLinkage` `1:1` 往返容差放宽为 `1 step`。→ **钉死清单**：Spec §5 全量 28 个 `RenderStateBuilderTests` 用例、`PinchZoomModelTests` 4 个、`TrainingEnginePinchTests` 2 个、`PanLinkageTests` 2 个、`TrainingEnginePanLinkageTests` 2 个逐一核对。

---

## Task 1：`RenderStateBuilder` 左右安全留白、少根数右对齐与跨层对齐（TDD）

### 目标文件
- 测试新增/修改：
  - `ios/Contracts/Tests/KlineTrainerContractsTests/Render/RenderStateBuilderTests.swift`
  - `ios/Contracts/Tests/KlineTrainerContractsTests/GeometryTests.swift`
  - `ios/Contracts/Tests/KlineTrainerContractsTests/Render/CrosshairLayoutTests.swift`
  - `ios/Contracts/Tests/KlineTrainerContractsTests/Render/AxisGridLayoutTests.swift`
  - `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DefaultDrawingInputControllerTests.swift`
- 生产修改（仅限指定 hunk）：
  - `ios/Contracts/Sources/KlineTrainerContracts/Render/RenderStateBuilder.swift`（`~L11-15` 常量/助手与 `~L346-501` 中的 `GeometryCore`、`geometryCore`、`offsetBounds` 注释、`makeViewport`）

### 步骤

1. **Step 1.1（RED）— 在测试文件先补齐失败测试**
   - 在 `RenderStateBuilderTests.swift` 新增以下聚焦 `@Test`：
     - `horizontalSafeMarginAtRestAndDuringScroll`：遍历 `target ∈ [20, 80, 240]` × `mainWidth ∈ [820, 800, 390, 375]`，校验静息态（`offset = 0` 与 `offset = maxOffset`）最左根左边框 `== 1.15 * step >= 1.0 * step`、最右根右边框 `== mainWidth - 1.15 * step <= mainWidth - 1.0 * step`，且在 `scrollShift ∈ [0, step)` 亚像素滑动中最右根右边框 `< mainWidth - 0.15 * step < mainWidth`。
     - `fewBarRightAlignmentAndContinuity`：覆盖已揭示根数 `1 / 10 (candleCount=10 与 candleCount=200) / 79 / 80 / 81 / 120`（`target = 80`、`W = 820` 等宽度），校验 `<= 80` 时 `startIndex == 0`、`visibleCount == revealedCount`、`pixelShift == margin + CGFloat(target - revealedCount) * step`、最新根中心 `indexToX(currentIdx) == mainWidth - 1.5 * step`、`offsetBounds == [0, 0]`、`bounceEdges == []`；校验 `79 -> 80 -> 81` 连续过渡最新根零像素跳变且 `sliceEnd == currentIdx + 1` 禁前窥。
     - `fewBarNoLookaheadAndBranchOrderInvariant`：以 `10 根`（`target = 80, upperBound == 0`）测试 `offset ∈ [-25, 0, +25, +500]`，断言全部产生完全一致的 `startIndex == 0`、`visibleCount == 10`、`pixelShift == margin + 70 * step`（防回归 `if startIndex == upperBound` 与 `else if startIndex == 0` 分支顺序），且 `emptyCandles_offsetBoundsDegeneratesSafely` 验证 `candleCount == 0` 搭配 `currentIdx ∈ [0, 100]` 仍返 `[0, 0]`。
     - `oldestEdgePinAndOverscrollWithMargin`：验证 `upperBound > 0` 时，最老边 `offset = maxOffset` 落 `startIndex == 0` / `pixelShift == margin`、`offset = maxOffset + 25` 落 `pixelShift == margin + 25`、最新边负偏移 `offset = -25` 硬钳 `startIndex == upperBound` / `pixelShift == margin`。
   - 在 `GeometryTests.swift`（`CoordinateMapper` / `IndicatorMapper` 测试套件）新增 1 个聚焦 `@Test`：
     - 验证在右对齐大 `pixelShift`（`revealedCount ∈ [1, 10, 79]`、`mainWidth ∈ [820, 800, 390, 375]`、`displayScale ∈ [1, 2, 3]`）下，`CoordinateMapper` 恒满足 `xToIndex(indexToX(i)) == i` 与 `nearestIndex(forX: indexToX(i)) == i`，且 `IndicatorMapper.indexToX(i) == CoordinateMapper.indexToX(i)`。
   - 在 `CrosshairLayoutTests.swift` 新增 1 个 `@Test`：构造与 `RenderStateBuilder.makeViewport` 同源的右对齐 `10 根` 视口（`target = 80, W = 820, step = 10, pixelShift = 715`），验证长按左侧空白区（如 `x = 10`）钳制吸附到 `candles.startIndex (0)` 且竖线对齐 `indexToX(0)`，长按最右根右侧留白区（`x = 815`）吸附到 `9`。
   - 在 `AxisGridLayoutTests.swift` 新增 1 个 `@Test`：构造右对齐 `10 根` 视口，验证 `AxisGridLayout.timeTicks` 所有垂直网格线 `from.x` 精确等于 `mapper.indexToX(idx)` 且全数落在 `[margin, mainWidth - margin]`，左侧空白区无伪竖线。
   - 在 `DefaultDrawingInputControllerTests.swift` 新增 1 个 `@Test`：构造右对齐 `10 根` 视口，验证点击左侧空白区（`x = 10`, `nearestIndex < vp.startIndex`）fail-closed 返回 `nil`，点击 `x = indexToX(9)` 正常生成 `candleIndex == 9` 的锚点。
   - 运行定向测试确认 RED：
     ```bash
     cd ios/Contracts && swift test --filter "horizontalSafeMarginAtRestAndDuringScroll|fewBarRightAlignmentAndContinuity|fewBarNoLookaheadAndBranchOrderInvariant|oldestEdgePinAndOverscrollWithMargin"
     ```
     预期：新建测试因旧公式 (`step = W/80`, `pixelShift = 0`) FAIL。

2. **Step 1.2（GREEN）— 修改 `RenderStateBuilder.swift` 指定 hunk**
   - 仅修改顶部常数段（`~L11-15`）：
     ```swift
     static let defaultVisibleCount = 80
     static let candleWidthRatio: CGFloat = 0.7
     static let horizontalPaddingSlotCount = 2
     static let horizontalSafeMarginSteps: CGFloat = 1.5

     static func candleStep(mainFrameWidth: CGFloat, targetVisibleCount: Int) -> CGFloat {
         mainFrameWidth / CGFloat(targetVisibleCount + horizontalPaddingSlotCount)
     }

     static func horizontalMargin(candleStep: CGFloat) -> CGFloat {
         candleStep * horizontalSafeMarginSteps
     }
     ```
   - 仅修改 `GeometryCore`、`geometryCore`、`offsetBounds`（注释与语义保持一致，完整保留 `guard core.visibleCount > 0, core.candleStep.isFinite, core.candleStep > 0, core.upperBound > 0` 守卫）与 `makeViewport`（`~L346-501`）：
     - `GeometryCore` 增加 `let horizontalMargin: CGFloat`；
     - `geometryCore` 计算 `candleStep = Self.candleStep(mainFrameWidth: mainFrameWidth, targetVisibleCount: target)`、`horizontalMargin = Self.horizontalMargin(candleStep: candleStep)`、`baseStartIndex = currentIdx - (target - 1)`、`upperBound = max(0, baseStartIndex)`；
     - `makeViewport` 按「`rightAlignShift` + 先判 `startIndex == upperBound` 再判 `else if startIndex == 0` 的 `scrollShift`」算出 `pixelShift = core.horizontalMargin + rightAlignShift + scrollShift`。
     - 同步更新受影响片段的过时注释（如原 `pixelShift = 0` 描述）。

3. **Step 1.3 — 同步更新 `RenderStateBuilderTests.swift` 旧断言（Spec §5 第 1 项共 28 个用例）**
   - 更新以下用例中的 `candleStep = W / (target + 2)`、`baseStartIndex = currentIdx - (target - 1)` 与 `pixelShift = horizontalMargin + rightAlignShift + scrollShift` 期望，**绝不删弱任何边界/硬钳/禁前窥/回弹断言**：
     `geometry`, `anchorShortHistory`, `offsetMidScroll`, `offsetNegative`, `saturateLeftClamped`, `saturateRightClamped`, `saturateLeftExactBoundary`, `saturateRightExactBoundary`, `geometryCore_known`, `offsetBounds_known`, `offsetBounds_matchesRenderClamp`, `offsetBounds_minOffsetIsHardClampNotSpring`, `offsetBounds_degenerate`, `offsetBounds_earlyTickNoScrollRoom`, `offsetBounds_spanEqualsUpperBoundStep`, `offsetBounds_roundTripNonIntegral`, `b4OverscrollOldestEdge`, `b4OldestEdgePinned`, `b4InteriorUnchanged`, `b4EarlyTickPinned`, `b4NewestEdgePinnedWithScrollSpace`, `explicitEightyMatchesGolden`, `fortyVisible`, `oneSixtyVisibleSaturates`, `leftFillWhenDataShort`, `zeroFallsBackToEighty`, `endToEndFocusInvariant`, `backwardScrollReachesOldest`。
   - 特别检查 `offsetBounds_minOffsetIsHardClampNotSpring`：验证 `pixelShift == margin`（即 `scrollShift == 0` 且最新根中心 `== mainWidth - margin`）、`maxVisibleIndex == currentIdx`（无前向间隙与未来数据揭示）。

4. **Step 1.4 — 定向验证并提交 Task 1**
   - 执行：
     ```bash
     cd ios/Contracts && swift test --filter "RenderStateBuilderTests|GeometryTests|CrosshairLayoutTests|AxisGridLayoutTests|DefaultDrawingInputControllerTests"
     ```
   - 验证全部通过，并用 `git diff -- ios/Contracts/Sources/KlineTrainerContracts/Render/RenderStateBuilder.swift` 自检仅触及两个允许 hunk。
   - 提交 Task 1。

---

## Task 2：`PinchZoomModel` 同步公式与缩放 / 联动测试（TDD）

### 目标文件
- 生产修改：
  - `ios/Contracts/Sources/KlineTrainerContracts/Render/PinchZoomModel.swift`
- 测试新增/修改：
  - `ios/Contracts/Tests/KlineTrainerContractsTests/Render/PinchZoomModelTests.swift`
  - `ios/Contracts/Tests/KlineTrainerContractsTests/TrainingEnginePinchTests.swift`
  - `ios/Contracts/Tests/KlineTrainerContractsTests/PanLinkageTests.swift`
  - `ios/Contracts/Tests/KlineTrainerContractsTests/TrainingEnginePanLinkageTests.swift`

### 步骤

1. **Step 2.1（RED）— 补齐缩放焦点与少根数缩放解锁测试**
   - 在 `PinchZoomModelTests` 新增/扩展聚焦 `@Test`（2 个以内）：
     - `rezoomOffset_preservesFocusWithSafeMargin`：验证基于 `newStep = RenderStateBuilder.candleStep(...)` 与 `newMargin = RenderStateBuilder.horizontalMargin(...)` 计算的 `offset'` 代入新视口后使 `x_after(uBefore) == focusX`。
     - `identityCount_exactAtInteriorNewestAndOldestPins`：当 `newCount == currentCount` 时，分别在内段、最新边 pin（`offset == 0`）、最老边 pin（`offset == maxOffset`）三种状态校验 `abs(offset' - offset) < 1e-6`。
   - 在 `TrainingEnginePinchTests` 新增 2 个 `@Test`：
     - `fewBarTenCandlesZoomInRemainsRightAligned`：10 根 K 线周期从 `80` 放大至 `20`，验证最新根仍右对齐至 `mainWidth - 1.5 * newStep`、`offsetBounds == [0, 0]`、`bounceEdges == []`、无前窥。
     - `thirtyCandlesZoomInUnlocksScroll`：30 根 K 线周期在 `visibleCount == 80` 时右对齐且 `offsetBounds == [0, 0]`，放大至 `visibleCount == 20` 后验证 `upperBound == 10`、`offsetBounds.maxOffset == roundTripEdge(integer: 10, step: newStep) > 0`、`bounceEdges == [.max]` 且焦点 K 线维持在交互误差范围内。
   - 运行定向测试确认 RED：
     ```bash
     cd ios/Contracts && swift test --filter "PinchZoomModelTests|TrainingEnginePinchTests"
     ```

2. **Step 2.2（GREEN）— 更新 `PinchZoomModel.swift`**
   - 在 `PinchZoomModel.rezoomOffset`（`L23-37`）复用 `RenderStateBuilder.candleStep` 与 `RenderStateBuilder.horizontalMargin`：
     ```swift
     public static func rezoomOffset(viewport: ChartViewport, currentIdx: Int,
                                     focusX: CGFloat, newCount: Int,
                                     mainWidth: CGFloat) -> CGFloat {
         let uBefore = CGFloat(viewport.startIndex)
             + (focusX - viewport.pixelShift) / viewport.geometry.candleStep
         let newStep = RenderStateBuilder.candleStep(mainFrameWidth: mainWidth, targetVisibleCount: newCount)
         let newMargin = RenderStateBuilder.horizontalMargin(candleStep: newStep)
         return (focusX - newMargin) - (uBefore - CGFloat(currentIdx) + CGFloat(newCount) - 1) * newStep
     }
     ```
   - 同步更新函数注释公式为 `(focusX - newMargin) - (uBefore - currentIdx + N' - 1) * newStep`。

3. **Step 2.3 — 同步更新 Spec §5 其余既有测试断言（第 2~4 项）**
   - `PinchZoomModelTests`：`rightEdgeFocusYieldsZero`、`midFocusZoomIn`、`nonzeroOffsetZoomOut`、`identityCountKeepsOffset` 统一通过 `RenderStateBuilder.candleStep` 与 `RenderStateBuilder.horizontalMargin` 构造测试夹具。
   - `TrainingEnginePinchTests`：`freeScrollingFocusOnFuturePinsToRevealedEdge`、`freeScrollingFocusInvariantMidTickRevealedCandle` 更新期望 `pixelShift`（含 `margin + rightAlignShift`）与已揭示 `fx`。
   - `PanLinkageTests`（`sameRoundTrip`、`preAxisZeroBucketRoundTripDoesNotCollapse`）与 `TrainingEnginePanLinkageTests`（`dragUpperDrivesLower`、`dragLowerDrivesUpper`）：将依赖旧 `800 / 80 = 10` 整除的硬编码 `300 / 250 / 50` 改为基于 `let step = RenderStateBuilder.candleStep(mainFrameWidth: ..., targetVisibleCount: ...)` 的 `30 * step` / `25 * step` / `5 * step`（或整除宽度 `820`），保持 `1:1` 精确往返（`< 1e-6`）强度。

4. **Step 2.4 — 全量 host `swift test` 验证并提交 Task 2**
   - 运行 `cd ios/Contracts && swift test`，确认全部 suite（含 `DrawingNodeDrag*`、`DrawingLoupe*`、`EdgeBounceModel*`、`TrainingEngineBounceWiringTests`、`TrainingEngineDragDampingTests` 与 11 种画线工具测试）100% 通过。
   - 提交 Task 2。

---

## 全量验证门禁与隔离审计（交付前逐项必跑）

1. Host 全量单测：`cd ios/Contracts && swift test`
2. Catalyst 门禁自测：`bash .github/scripts/catalyst-gate.test.sh`
3. Mac Catalyst 编译与测试（清理旧 `/tmp/catalyst.xcresult` 后按 `.github/workflows/catalyst-build.yml` 原命令执行，输出 `/tmp/catalyst-build.log`）：
   - `cd ios/Contracts && xcodebuild test -scheme KlineTrainerContracts-Package -destination 'platform=macOS,variant=Mac Catalyst' -only-testing:KlineTrainerContractsTests -derivedDataPath /tmp/derived -resultBundlePath /tmp/catalyst.xcresult`
   - `bash .github/scripts/catalyst-gate.sh /tmp/catalyst-build.log`
   - 检查实测数量在 `catalyst-total-baseline.txt` (`2447 ± 30`) 内。
4. iOS App Simulator 编译（按 `.github/workflows/app-build.yml`）：
   - `xcodebuild build -project ios/KlineTrainer/KlineTrainer.xcodeproj -scheme KlineTrainer -destination 'generic/platform=iOS Simulator' -derivedDataPath /tmp/app-derived CODE_SIGNING_ALLOWED=NO`
   - 检查 `** BUILD SUCCEEDED **`、无 `** BUILD FAILED **` 与编译 `error:`。
5. Swift 质量检查：`./scripts/quality-check.sh --swift`
6. 并行隔离审计：
   - `git diff --name-only origin/main` 确认零越界文件；
   - `git diff origin/main -- ios/Contracts/Sources/KlineTrainerContracts/Render/RenderStateBuilder.swift` 确认仅改 `~L11-15` 与 `~L346-501`（限 `GeometryCore` / `geometryCore` / `offsetBounds` 注释 / `makeViewport`）。
7. 独立 L2 Pre-PR 评审（`omp / opencode-go / glm-5.3 / high`）PASS 并清理临时产物。

---

## 独立 Plan 评审记录（Review Routing V1.7.1）

```text
Review: Plan docs/superpowers/plans/2026-12-05-chart-horizontal-margin-right-align.md
Tier: L2
Reviewer requested: omp / opencode-go / glm-5.3 / high
Runtime observed: provider=opencode-go, model=glm-5.3, stopReason=stop, errors=[], tools=[glob, grep, read]
Reason: W3 视口几何重构 TDD 实施计划门禁
Outcome: PASS (Round 2；Round 1 CHANGES_REQUIRED 已闭环)
Rounds: 2 / 3 / 6
Failed invocations: 0
Fallback / escalation: none
Budget extensions: none
Unresolved blockers: none
```
