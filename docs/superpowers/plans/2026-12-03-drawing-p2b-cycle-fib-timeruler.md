# P2b：周期线 `CycleLineTool` + 斐波那契 `FibonacciTimeTool` + 时间尺 `TimeRulerTool` + 无节点拖线与原子多锚 Undo Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 在独立分支 `drawing/p2b-cycle-fib-timeruler`（基于 `origin/main` `94a36e9c`）上交付 iOS 画线工具 P2b：新增 `CycleLineTool`（周期线，2 锚无节点）、`FibonacciTimeTool`（斐波那契，1 锚无节点）、`TimeRulerTool`（时间尺，2 锚有节点 + `TimeRulerMetrics`），建立 `toolsWithNodes`（8）⊔ `toolsWithoutNodes`（2）= `implemented`（10）互斥完备分区，升级 `DrawingSession.NodeDragPayload` 与 `TrainingEngine.updateDrawingAnchors` 原子多锚写入（单次拖动 = 1 条 `.replaced` 撤销），扩展 `KLineView+Drawing` 文本分发与 `DrawingTypeOverlay` 10 工具 6+4 紧凑两行布局，同步 15 处 `.cycle` 测试桩到 `.text` 与全量 `beginNodeDrag` / 源码守卫并通过三项 iOS 验证门。

**Architecture:** 跨平台 CoreGraphics 层新增 `CycleLineTool`、`FibonacciTimeTool`、`TimeRulerTool`、`TimeRulerMetrics` 与 `DrawingVerticalLabelLayout`（`DrawingLabelLayout.swift` 扩展），保持 `DrawingTool` 协议签名不变并由各自 `nonisolated static visibleGeometry` 单点驱动绘制/命中/可见性；`DrawingSession` 以 `NodeDragPayload`（`.single` / `.all`）+ `NodeDragMode` 统一承载单锚、间距、整体平移与水平同步拖动，严守 G15 全文件恰好 2 处 `nodeDragOwner =`；`TrainingEngine.updateDrawingAnchors` 逐条镜像 `updateDrawingAnchor` 6 道守卫与 D80 未变返回 `true`（禁止 `performDrawingAction` 以守住 U-G5）；UIKit 层通过 `KLineRenderState.timeRulerDays` → `KLineView` → `KLineView+Drawing` 零决策绘制标注并在 `DrawingTypeOverlay` 渲染 6+4 两行（总高约 `78pt` ≤ `86pt`）。

**Tech Stack:** Swift 6 (`swift-testing` / XCTest)、CoreGraphics、SwiftUI/UIKit（`#if canImport(UIKit)` + Mac Catalyst 门）、SQLite/GRDB (`KlineTrainerPersistence`)。

**Spec:** [`docs/superpowers/specs/2026-12-03-drawing-tools-P2b-cycle-fib-timeruler-design.md`](../specs/2026-12-03-drawing-tools-P2b-cycle-fib-timeruler-design.md)（决策 D175–D183；已通过 L2 Spec Review）

**Plan Review 记录（`review-routing` V1.7.1）：**

```text
Review: Plan Review / docs/superpowers/plans/2026-12-03-drawing-p2b-cycle-fib-timeruler.md
Tier: L2
Reviewer requested: omp / opencode-go / glm-5.3 / high (repository_read_only, tools: read,grep,glob)
Runtime observed (R1): exit=0, provider=opencode-go, model=glm-5.3, events=10182, tool_calls=144, errors=none -> CHANGES_REQUIRED (1 Blocking: DrawingStylePanelSourceGuardTests.mirrorFlipsOnlyTwoBlocks bare Spacer(); 2 Major: pin all 3 .all fallback call sites in ChartContainerView + drop mid-step compile in Task 5 Step 1 & enumerate 8 updateNodeDragCurrent sites; 4 Minor)
Runtime observed (R2): exit=0, provider=opencode-go, model=glm-5.3, events=1771, tool_calls=15, errors=none -> PASS
Reason: W3 必需 Plan Review 门；核实 D175–D183 全覆盖、跨 Task 编译依赖、15 文件 .cycle 桩与 24+8 调用点清零及全套源码守卫不变量
Outcome: PASS（0 Blocking / 0 Major；2 条 implementer-facing Minor 已记录：DrawingUndoSourceGuardTests:317 文案同步、TrendLineEditRouterTests 删除旧 toolsWithNodes == expected 行改为分区断言）
Rounds: 2 / 3 / 6
Failed invocations: 0
Fallback / escalation: none
Budget extensions: none
Unresolved blockers: none
```

---

## Global Constraints

- **并行隔离禁区（严禁触碰）**：`backend/**`、`docs/runbooks/**`、`docs/governance/**`、`kline_trainer_*`、`DefaultTrainingSetReader.swift`、`DefaultZipExtractor.swift`、`KlineTrainerApp.swift`、`AppConfig.swift`。
- **契约与迁移不变**：`Models.CONTRACT_VERSION` 维持 `"1.16"`，`PRAGMA user_version` 维持 `8`，零 DB 迁移；只修改 `Models.swift:46` `DrawingToolType.implemented`。
- **明确不做**：不做 P3（`TextTool` 与文字输入）、不做 P4（局部放大镜与高低点吸附开关）、不做 P5（复盘删除/隐藏画线）、不做 P6（主页全局默认画线配置）。
- **用户拍板决议（1a-A–6A，不可偏离）**：
  - **1a-A / 1b-A**：`.cycle`/`.fib` 无底色；选中态按 D108 显式例外叠加同色柔光晕圈（`HorizontalLineTool.lineWidth(forThickness:) + 5.0, alpha: 0.22`，绝不用 `selectionRGBA` 蓝线），`.cycle` 额外在 `k == 1` 竖线中点 `(secondLineX, frame.midY)` 绘制自适应前景色（`DrawingNodeRenderer.inkRGBA(scheme:)`）双向柄 `◂|▸`。
  - **2a-A / 2b-A / 2c-A**：`.cycle` 标序号 `0, 1, 2, 3...`（`p1=0, p2=1`，反向则左延 `0, 1, 2, 3...`），`step == 0` fail-closed，拖第 2 根跨过 `a0` 翻转方向、落 `a0` 钳位至可视界内合法邻居；`.fib` 仅向右画去重数列 `0, 1, 2, 3, 5, 8, 13, 21, 34, 55, 89...` 并标该偏移数；`.cycle` 暴露 `triggersLoupeOnDrag = true`，`.fib` 暴露 `triggersLoupeOnDrag = false`。
  - **3a-A / 3b-A / 3c-A**：`.timeRuler` 根数 `N = abs(idx2 - idx1) + 1`（同根 `N < 2` fail-closed）；整数天数 `M` 由 `RenderStateBuilder.make` 在 `applyNodeDragOverride` 之后从 `engine.allCandles[period]` 按 `TrainingSetPeriodSemantics.shanghaiCalendar` `startOfDay` 计算 `max(1, abs(dayDiff))`（越界索引回退 6 周期固定系数并 `max(1, ...)`），文本 `"\(N) 根 ≈ \(M) 天"`；`commitPending` 统一 `a1.price = a0.price`，拖节点同步两端 `price`。
  - **4A / 5A**：保留 D174 2A（`.draw && pendingAnchors.isEmpty && !isPolylineDraftActive` 时直拖已自动选中无节点线）；无节点拖线纯横向 `delta.index` 不改 `price`，未命中时一字不变落回 D32；`.translateAll` 钳位确保至少 1 条竖线留在主图框内（允许锚 0 出左界）。
  - **6A**：`DrawingTypeOverlay` 6+4 紧凑两行 `VStack`（钮 `38×30pt`、`spacing: 8`、行距 `6pt`，Row 1 = 6 钮，Row 2 = 4 钮 + `Spacer()` + `⇅` `32×32pt`，总高约 `78pt` ≤ `86pt`；保留裸 `Spacer()` 字面量以通过 `DrawingStylePanelSourceGuardTests.mirrorFlipsOnlyTwoBlocks`）。
- **关键源码守卫不变量**：
  - `DrawingUndoSourceGuardTests`：`TrainingEngine` 写入表新增 `"updateDrawingAnchors": 1`（`total: 12 -> 13`）；U-G5 全仓 `performDrawingAction` **恰好 1 处**调用点保持不变；
  - `NodeDragSourceGuardTests`：保留 G2（`captureNodeDragCandidate` 含 `hitTestNode(` 且零 `DrawingHitTester`）、G3①、G6、G8、G9、G10、G14，同步 G15（`beginNodeDrag(_ owner: NodeDragOwner, payload: NodeDragPayload)` 与 `nodeDragPayload =`、`nodeDragPayload = nil`，全文件恰好 2 处 `nodeDragOwner =`）；
  - `DrawingToolStyleMatrixGuardTests`：保留 6 处 `styleRules[` 查表与 4 文件 `isRenderableSubType`；
  - Catalyst 基线同步：新增 UIKit-gated 测试或总用例变化时使用 `uikit-expected-tests.py` 更新 `.github/scripts/catalyst-uikit-baseline.txt`、`.github/scripts/catalyst-total-baseline.txt`、`fixtures/pass-main-current.log`、`fixtures/all-passed.tests.json` 与 `catalyst-gate.test.sh`。

## Review Focus

1. **周期线 `step == 0` fail-closed、`step < 0` 左延、`.cycleSpacing` 跨 `a0` 翻转与边界端点钳位，以及 `k == 1` 离屏恢复**：`a0` 恰在视口左右端点时拖第 2 根朝边界外压不得产生 `step == 0`；`k == 1` 滑出屏幕使 `secondLineX == nil` 时仍可通过 `.otherLine` `.translateAll` 拖回（Task 1 `CycleLineToolTests` + Task 5 `CycleFibTimeRulerIntegrationTests`）。
2. **斐波那契去重数列 `0,1,2,3,5,8...`、极端偏移下闭式/有限步 `.translateAll` 可见性钳位与全局标签去碰撞**：锚 0 滑至视口左侧远端时 `offsetsUpTo` 与 `.translateAll` 边界求解仍在 `O(1)` 完成不超时不溢出，且右缘翻左标签不与左侧较早接纳的可见标签互相遮挡（Task 1 `DrawingLabelLayoutTests` + Task 2 `FibonacciTimeToolTests` + Task 5 `CycleFibTimeRulerIntegrationTests`）。
3. **时间尺实日历天数、6 周期越界回退、日内保底 `1` 天与拖动节点同步等高实时重算**：验证 `N = abs+1`（含同根 `N < 2` fail-closed）、日内同天返 `1`、跨周末自然日差、6 周期越界系数回退、`commitPending` 自动等高，以及拖动任一节点时两端同价实时刷新 `KLineRenderState.timeRulerDays`（Task 3 `TimeRulerToolTests` + Task 5 `CycleFibTimeRulerIntegrationTests`）。
4. **`updateDrawingAnchors` 6 道守卫 + D80 未变返 `true` + 单条撤销 + 全套源码守卫零退化**：验证 `anchors == old.anchors` 返回 `true` 且 `drawingsRevision` 与撤销栈零变化，改变多锚仅压 1 条 `.replaced`，且 `DrawingUndoSourceGuardTests` U-G5 与 `NodeDragSourceGuardTests` G2/G3/G6/G8/G10/G14/G15 全绿（Task 5）。
5. **10 工具 6+4 两行 `DrawingTypeOverlay` 在 374/414pt 宽度高度 `<= 86pt`、屏蔽罩完整覆盖、四态不变量与 3 工具 `DrawingStyleParams` Catalyst 实例化**：验证 `DrawingTapHitShieldTests`、`DrawingLayoutInvariantTests` 与 `DrawingInteractionUISourceGuardTests` 全绿（Task 6）。

---

### Task 1：`DrawingVerticalLabelLayout` 与 `CycleLineTool` 纯几何、渲染与命中

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingLabelLayout.swift`
- Create: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/CycleLineTool.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingLabelLayoutTests.swift`
- Create: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/CycleLineToolTests.swift`

**Interfaces:**
- Consumes: `DrawingTool`, `DrawingAnchor`, `DrawingObject`, `CoordinateMapper`, `HorizontalLineTool.lineWidth(forThickness:)`, `HorizontalLineTool.dashPattern(for:)`, `DrawingColorResolver.resolve(_:scheme:)`, `DrawingNodeRenderer.inkRGBA(scheme:)`, `DrawingNodeGeometry.hitRadius`.
- Produces:
  - `VerticalLineLabelItem: Equatable, Sendable { lineX: CGFloat, text: String }`、`PlacedVerticalLabel: Equatable, Sendable { text: String, rect: CGRect }`、`DrawingVerticalLabelLayout.layout(items:mainChartFrame:measure:)`
  - `@MainActor public struct CycleLineTool: DrawingTool`（`type == .cycle`, `requiredAnchors == 2...2`, `triggersLoupeOnDrag == true`）
  - `CycleLineHitRole` (`.secondLine`, `.otherLine`)、`CycleLineSegment`、`CycleLineGeometry`、`CycleLineTool.visibleGeometry(drawing:mapper:)`、`CycleLineTool.hitRole(drawing:point:mapper:)`

- [ ] **Step 1: 编写失败单测 `DrawingLabelLayoutTests` 扩展与 `CycleLineToolTests.swift`**
  - 测 `DrawingVerticalLabelLayout`：贴底内缘（`maxY - 2 - h`）；首选右侧（`lineX + 3`）；右缘越界翻左侧不压竖线；全局已接纳矩形集合水平碰撞检测（含前面有标签被跳过后右缘翻左不重叠非邻近标签）；`height + 2 > frame.height` fail-closed；无偏移篡改。
  - 测 `CycleLineToolTests`：`type == .cycle`、`requiredAnchors == 2...2`、`triggersLoupeOnDrag == true`；`step > 0` 向右与 `step < 0` 向左序列；`step == 0` fail-closed（`visibleGeometry == nil`, `isVisible == false`, `hitTest == false`）；锚 0 出左/右界但后续 `k >= 0` 入框时 `visibleGeometry != nil` 且含 `k >= 0` 大偏移不溢出（如 `a0 = -1_000_000, step = 100`）；`k == 1` 在框外时 `secondLineX == nil` 且 `hitRole` 不返 `.secondLine`；`hitRole` 对 `.secondLine` vs `.otherLine` 区分及等距仲裁倾向 `ordinalK == 1`；host `CGContext` bitmap 检验 `isSelected: true` 使用 `drawing.colorToken` 晕圈而非蓝色 `selectionRGBA`。

- [ ] **Step 2: 运行定向 `swift test` 验证红灯**
  Run: `TMPDIR=/tmp CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache swift test --disable-sandbox --package-path ios/Contracts --filter "CycleLineToolTests|DrawingLabelLayoutTests"`
  Expected: FAIL（新类型尚未定义）。

- [ ] **Step 3: 实现 `DrawingVerticalLabelLayout` 与 `CycleLineTool.swift`**
  - `DrawingLabelLayout.swift` 增加 `VerticalLineLabelItem`、`PlacedVerticalLabel` 与 `DrawingVerticalLabelLayout.layout`（`bottomInset = 2, sideGap = 3, minClearance = 4`，按线 X 左→右接纳，维护全部已接纳矩形列表做 `minClearance` 碰撞检测）。
  - `CycleLineTool.swift` 实现 `CycleLineHitRole`、`CycleLineSegment`、`CycleLineGeometry`、`visibleGeometry(drawing:mapper:)`（`Int64` 闭式推导 `kMin`/`kMax`）、`hitRole(drawing:point:mapper:)`、`render`（无填充、同色柔光晕圈、`22×16pt` `◂|▸` 双向手柄）、`hitTest`、`isVisible`。

- [ ] **Step 4: 运行定向 `swift test` 验证转绿**
  Run: `TMPDIR=/tmp CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache swift test --disable-sandbox --package-path ios/Contracts --filter "CycleLineToolTests|DrawingLabelLayoutTests"`
  Expected: PASS（0 failures）。

- [ ] **Step 5: 提交 Task 1**
  ```bash
  git add ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingLabelLayout.swift \
    ios/Contracts/Sources/KlineTrainerContracts/Drawing/CycleLineTool.swift \
    ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingLabelLayoutTests.swift \
    ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/CycleLineToolTests.swift
  git commit -m "feat(drawing): add DrawingVerticalLabelLayout and CycleLineTool"
  ```

---

### Task 2：`FibonacciTimeTool` 纯几何、去重数列、渲染与命中

**Files:**
- Create: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/FibonacciTimeTool.swift`
- Create: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/FibonacciTimeToolTests.swift`

**Interfaces:**
- Consumes: `DrawingTool`, `DrawingAnchor`, `DrawingObject`, `CoordinateMapper`, `HorizontalLineTool.lineWidth(forThickness:)`, `HorizontalLineTool.dashPattern(for:)`, `DrawingColorResolver.resolve(_:scheme:)`, `DrawingNodeGeometry.hitRadius`.
- Produces:
  - `@MainActor public struct FibonacciTimeTool: DrawingTool`（`type == .fib`, `requiredAnchors == 1...1`, `triggersLoupeOnDrag == false`）
  - `FibLineSegment`、`FibTimeGeometry`、`offsetsUpTo(maxOffset:)`、`visibleGeometry(drawing:mapper:)`

- [ ] **Step 1: 编写失败单测 `FibonacciTimeToolTests.swift`**
  - 测 `type == .fib`、`requiredAnchors == 1...1`、`triggersLoupeOnDrag == false`；`offsetsUpTo(100) == [0, 1, 2, 3, 5, 8, 13, 21, 34, 55, 89]`（无重复 `1`）及负数返回空数组、超大值不溢出；仅向右侧延展，锚点在右缘外返回 `nil`、锚点出左缘而高阶斐波那契落入框内返回可见线段；`hitTest` 11pt 容差命中与空隙拒绝；host `CGContext` bitmap 检验选中叠加同色柔光晕圈（非蓝色）、无间距手柄与无背景填充。

- [ ] **Step 2: 运行定向 `swift test` 验证红灯**
  Run: `TMPDIR=/tmp CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache swift test --disable-sandbox --package-path ios/Contracts --filter "FibonacciTimeToolTests"`
  Expected: FAIL。

- [ ] **Step 3: 实现 `FibonacciTimeTool.swift`**
  - 实现去重 `offsetsUpTo`（`addingReportingOverflow` 防溢出）、`visibleGeometry`、`render`（无底色、同色柔光晕圈、`clip(to: frame)`）、`hitTest`（`11pt` 水平容差 + 框内垂直范围）、`isVisible`。

- [ ] **Step 4: 运行定向 `swift test` 验证转绿**
  Run: `TMPDIR=/tmp CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache swift test --disable-sandbox --package-path ios/Contracts --filter "FibonacciTimeToolTests"`
  Expected: PASS（0 failures）。

- [ ] **Step 5: 提交 Task 2**
  ```bash
  git add ios/Contracts/Sources/KlineTrainerContracts/Drawing/FibonacciTimeTool.swift \
    ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/FibonacciTimeToolTests.swift
  git commit -m "feat(drawing): add FibonacciTimeTool with deduplicated sequence and no-blue halo"
  ```

---

### Task 3：`TimeRulerMetrics` 与 `TimeRulerTool` 纯几何、实日历换算、渲染与命中

**Files:**
- Create: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/TimeRulerMetrics.swift`
- Create: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/TimeRulerTool.swift`
- Create: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/TimeRulerToolTests.swift`

**Interfaces:**
- Consumes: `DrawingTool`, `DrawingObject`, `DrawingAnchor`, `KLineCandle`, `Period`, `TrainingSetPeriodSemantics.shanghaiCalendar`, `CoordinateMapper`, `TrendLineTool.distanceFromPoint(_:toSegmentStart:end:)`, `HorizontalLineTool.lineWidth(forThickness:)`, `HorizontalLineTool.dashPattern(for:)`, `DrawingColorResolver.resolve(_:scheme:)`, `DrawingNodeGeometry.hitRadius`.
- Produces:
  - `TimeRulerMetrics`：`barCount(anchor0:anchor1:)`, `fallbackDays(bars:period:)`, `estimatedDays(drawing:period:candles:)`, `formattedText(bars:days:)`, `labelRect(geometry:textSize:mainChartFrame:)`
  - `@MainActor public struct TimeRulerTool: DrawingTool`（`type == .timeRuler`, `requiredAnchors == 2...2`）
  - `TimeRulerGeometry`、`TimeRulerTool.visibleGeometry(drawing:mapper:)`

- [ ] **Step 1: 编写失败单测 `TimeRulerToolTests.swift`**
  - 测 `TimeRulerMetrics`：`barCount` 双向 `abs(idx2 - idx1) + 1`（含防溢出）；上海时区日内同天返回 `1`（非 `0`）、跨周末自然日差（如周五到下周一 = `3`）、跨月/跨年准确差值；任意索引越界全覆盖 6 周期固定系数回退（`m3`/`m15`/`m60`/`daily`/`weekly`/`monthly`，均 `>= 1`）；`formattedText` 返回 `"\(N) 根 ≈ \(M) 天"`；`labelRect` 居中上方贴线、顶边溢出改放下方、水平不越界、极小框 fail-closed `nil`。
  - 测 `TimeRulerTool`：`a0.candleIndex == a1.candleIndex` fail-closed（`nil`）；价格超出可视 `[minY, maxY]` fail-closed；左/右裁剪段及 `startTickX`/`endTickX` 可见性；`hitTest` 命中水平度量线及两端 `±8pt` 小竖标（11pt 容差），空隙返回 `false`；`render` 忽略 `isSelected`（D108）。

- [ ] **Step 2: 运行定向 `swift test` 验证红灯**
  Run: `TMPDIR=/tmp CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache swift test --disable-sandbox --package-path ios/Contracts --filter "TimeRulerToolTests"`
  Expected: FAIL。

- [ ] **Step 3: 实现 `TimeRulerMetrics.swift` 与 `TimeRulerTool.swift`**

- [ ] **Step 4: 运行定向 `swift test` 验证转绿**
  Run: `TMPDIR=/tmp CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache swift test --disable-sandbox --package-path ios/Contracts --filter "TimeRulerToolTests"`
  Expected: PASS（0 failures）。

- [ ] **Step 5: 提交 Task 3**
  ```bash
  git add ios/Contracts/Sources/KlineTrainerContracts/Drawing/TimeRulerMetrics.swift \
    ios/Contracts/Sources/KlineTrainerContracts/Drawing/TimeRulerTool.swift \
    ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/TimeRulerToolTests.swift
  git commit -m "feat(drawing): add TimeRulerMetrics and TimeRulerTool"
  ```

---

### Task 4：登记拓展（10 工具）、样式矩阵、互斥节点分区、`.timeRuler` 提交归一化与 15 文件 `.cycle` 桩迁 `.text`

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Models/Models.swift:46`（仅扩 `implemented` 至 10 个，**不动 `CONTRACT_VERSION`**）
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingToolRegistry.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingStyleAvailability.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingNodeGeometry.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingSession.swift:394-419`（`commitPending` 归一化 `.timeRuler` 两端同价）
- Modify: Spec D183.1 所列 15 个既有测试文件（含 `DrawingNodeGeometryTests.swift` 互斥完备分区守卫、`TrendLineEditRouterTests.swift:34-41` 三集等价 + 分区重构、`DrawingToolStyleMatrixTests.swift` 10+3 与三工具全矩阵、`DrawingToolTypeCaseIterableTests.swift` 等）

- [ ] **Step 1: 先更新 15 处 `.cycle` 测试桩到 `.text` 并扩写分区/矩阵期望（红灯验证）**
  - 按 Spec D183.1 清单逐一更新 15 个文件；
  - `DrawingNodeGeometryTests.swift` 更新 `nodeTableIsSetEquality` 为 `toolsWithNodes.isDisjoint(with: toolsWithoutNodes)` 且 `union == DrawingToolType.implemented`（`8 ⊔ 2 = 10`），新增 `.cycle`/`.fib` `marks == []` 与 `.timeRuler` 产出 2 个节点断言；
  - `TrendLineEditRouterTests.swift:34-41` 更新为三集等价（`implemented == Registry == toolsWithStyleMatrix == 10`）+ `toolsWithNodes (8) ⊔ toolsWithoutNodes (2) == 10`；
  - `DrawingToolStyleMatrixTests.swift` 扩至注册表 10、表外 3、逐格验证 `.cycle`/`.fib`/`.timeRuler`（3×36 格）；
  - 创建路径 fail-closed：补充 `.cycle`（两锚同根 `step == 0`）与 `.timeRuler`（两锚同根 `N < 2`）经 `DrawingEditRouter.isDrawingVisible` 在提交落盘前被拒收的明确断言；
  - `TrainingEngineDrawingSessionTests.swift` 等顺带验证 `.timeRuler` 提交等高归一化。
  - 运行确认红灯：`TMPDIR=/tmp CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache swift test --disable-sandbox --package-path ios/Contracts --filter "DrawingNodeGeometryTests|DrawingToolStyleMatrixTests|TrendLineEditRouterTests|DrawingToolTypeCaseIterableTests"` → FAIL。

- [ ] **Step 2: 实施 5 个生产文件改动**
  - `Models.swift:46`、`DrawingToolRegistry.swift`、`DrawingStyleAvailability.swift`、`DrawingNodeGeometry.swift`（`toolsWithNodes` 8 + `toolsWithoutNodes` 2 + `!Self.toolsWithNodes.contains(drawing.toolType)` 早退 `[]`）、`DrawingSession.swift`（`commitPending` 对 `tool == .timeRuler && pendingAnchors.count >= 2` 归一化 `anchors[1].price = anchors[0].price`）。

- [ ] **Step 3: 运行全量 host `swift test`（含 `DrawingToolStyleMatrixGuardTests` 与 `ModelsTests`/`DrawingToolManagerTests`）验证全绿**
  Run: `TMPDIR=/tmp CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache swift test --disable-sandbox --package-path ios/Contracts`
  Expected: PASS（0 failures；检查 `CONTRACT_VERSION == "1.16"` 无改动）。

- [ ] **Step 4: 提交 Task 4**
  ```bash
  git add ios/Contracts/Sources/KlineTrainerContracts/Models/Models.swift \
    ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingToolRegistry.swift \
    ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingStyleAvailability.swift \
    ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingNodeGeometry.swift \
    ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingSession.swift \
    ios/Contracts/Tests/KlineTrainerContractsTests/
  git commit -m "feat(drawing): register cycle/fib/timeRuler, enforce node partition and migrate .text stubs"
  ```

---

### Task 5：原子 `TrainingEngine.updateDrawingAnchors`、统一 `NodeDragPayload`、无节点拖线、守卫同步与三组举证

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingEngine.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingSession.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingNodeDrag.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/KLineRenderState.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/RenderStateBuilder.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/ChartContainerView.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingUndoSourceGuardTests.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/ChartEngine/NodeDragSourceGuardTests.swift`
- Modify: Spec D183.2 所列 7 个 `beginNodeDrag` 调用测试文件（共 24 处调用：`NodeDragEditRouterGateTests`, `DrawingNodeDragSessionTests`, `GoldenWaveIntegrationTests`, `PolylineNodeDeleteTests`, `NodeDragRenderOverrideTests`, `NodeDragCandidateTests`, `TrainingEngineDrawingSessionTests`）
- Create: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/CycleFibTimeRulerIntegrationTests.swift`

- [ ] **Step 1: 升级 `DrawingSession` 拖动状态模型与 `NodeDragSourceGuardTests` G15 + 24 处 `beginNodeDrag` / 8 处 `updateNodeDragCurrent` 调用点（先完成模型与测试调用改造，待 Step 3 接通 `ChartContainerView` 后整体编译跑测）**
  - `DrawingSession`（含更新 `:23` 头注）：新增 `NodeDragMode`（`.singleAnchor`, `.cycleSpacing`, `.translateAll`, `.timeRulerHorizontal`）、`NodeDragOwner` 加默认 `mode: NodeDragMode = .singleAnchor`、新增 `NodeDragPayload`（`.single(DrawingAnchor)`, `.all([DrawingAnchor])`）、`@ObservationIgnored public private(set) var nodeDragPayload: NodeDragPayload?`、只读计算属性 `nodeDragCurrent`、唯一写入口 `beginNodeDrag(_ owner: NodeDragOwner, payload: NodeDragPayload)`（其中 `drawModeFocusedNodeIndex = (mode == .draw && (owner.mode == .singleAnchor || owner.mode == .timeRulerHorizontal)) ? owner.anchorIndex : nil`）、`updateNodeDragPayload(_ payload: NodeDragPayload)`、`endNodeDrag()`（同时清空 `nodeDragOwner = nil` 与 `nodeDragPayload = nil`）。
  - 同步 `NodeDragSourceGuardTests` G15（含 `:387` 注释提及）、7 个测试文件中 24 处 `beginNodeDrag` 调用，以及 3 个测试文件中 8 处 `updateNodeDragCurrent` 调用（`NodeDragEditRouterGateTests:246,255`、`DrawingNodeDragSessionTests:33,41,45`、`NodeDragRenderOverrideTests:127,155,422`）全部迁为 `updateNodeDragPayload(.single(...))`（注：`ChartContainerView.swift:581/:591` 在 Step 3 同步完成，故 Step 1 不中途跑测）。

- [ ] **Step 2: 编写 `CycleFibTimeRulerIntegrationTests.swift`（覆盖拖线、原子多锚、三处 `.all` 收尾兜底、守卫与三组硬举证，红灯验证）**
  - `updateDrawingAnchors` 6 道守卫（review 态、空/不存在 id、`locked == true`、`.text` 不可编辑、未来字段/枚举、长度不等、跨周期、`updated == old` D80 返回 `true` 且 `drawingsRevision` 不变无新撤销、成功替换记恰好 1 条 `.replaced` 并可 Undo/Redo）；
  - `.cycle` 拖第 2 根改步长（含跨过 `a0` 方向翻转、贴视口端点时不退化为 `step == 0`）；拖其它竖线 `.translateAll`（允许 `a0` 滑出左缘，至少留 1 根在视口，且整段拖动 = 撤销栈 1 条 `.replaced`）；`k == 1` 离屏后 `.otherLine` 拖回；
  - `.fib` 拖任意竖线 `.translateAll` 保持锚 0 出左缘仍有高阶线可见，1 条 `.replaced` Undo/Redo；
  - `.timeRuler` 提交等高 + 拖任一节点更新该端索引并**同步两端 `price`**（`RenderStateBuilder.make` 重建后 `KLineRenderState.timeRulerDays` 随拖动实时重算）；
  - **三处 `.all` 载荷兜底路径回归**（`.finalized` / `.ended ??` / `.ownedButGeometryUnavailable`）：验证 `.timeRulerHorizontal` 拖第 1 节点（`anchorIndex == 1`）或 `.cycle` `.translateAll` 在触发 `finalizeNodeDragInPlace` / `.ownedButGeometryUnavailable` 时读取完整 `session.nodeDragPayload`（绝不误用只取首锚的 `nodeDragCurrent` 覆盖错位或破坏双锚）；
  - `locked == true` 时三工具均不可拖动；`.draw` 态无 pending 自动选中时直拖可改 `.cycle`/`.fib`/`.timeRuler`（4A）；空白处拖拽走 D32 平移/甩切/缩放（`acceptNodeDragCandidate == false`）；
  - **举证 1（零迁移往返）**：三工具 `LossyDrawingArray` + `PendingReplay` JSON 往返无损，`CONTRACT_VERSION == "1.16"`、`user_version == 8`；
  - **举证 2（同周期不变量）**：使用 `TrainingEngineInteractionTests.engineMultiPeriod()` + `.toSmaller` 验证 `.m60` 切到 `.m15/.m60` 后可见面板保持一致，且正在进行的无节点/`.timeRuler` 拖动在切周期时作废清槽；
  - **举证 3（三路径持久化）**：`finalize`（`TrainingRecord`/编码）、`pending`（`PendingReplay` + `InMemoryPendingReplayRepository`）、`review`（`appendReviewDrawing` / `reviewDrawings` / `loadedReviewLossy.reconciled`）。

- [ ] **Step 3: 实现 `updateDrawingAnchors`、`DrawingNodeDrag.computePayload`、`RenderStateBuilder` / `KLineRenderState.timeRulerDays` 与 `ChartContainerView` 捕获/全载荷收尾**
  - `TrainingEngine.swift`：`updateDrawingAnchors`（严守无 `performDrawingAction`、D80 未变返 `true`、`recordDrawingUndoDelta(.replaced)`）；同步 `DrawingUndoSourceGuardTests.swift`（`total: 12 -> 13`）。
  - `DrawingNodeDrag.swift`：保留 `draggedAnchor`，实现 `computePayload` 4 分支（含闭式/有界 `.translateAll` 回退保证 ≥ 1 线入框、`.cycleSpacing` 防 `step == 0` 端点兜底、`.timeRulerHorizontal` 两端同价 + `clampIndex`）。
  - `KLineRenderState.swift` & `RenderStateBuilder.swift`：`timeRulerDays` 默认 `= [:]`，`applyNodeDragOverride` 消费 `nodeDragPayload`（支持 `.all`），override 后计算可见 `.timeRuler` 的 `TimeRulerMetrics.estimatedDays`。
  - `ChartContainerView.swift`：
    - 保持 `captureNodeDragCandidate(at point: CGPoint)`、`acceptNodeDragCandidate()`、`handleNodeDrag(translation:phase:)` 原签名且绝不出现 `DrawingHitTester`（G2/G3①/G6/G8/G9 全守）；
    - `.began`（`:581`）改调 `session.beginNodeDrag(c, payload: payload)`，`.changed`（`:591`）改调 `session.updateNodeDragPayload(payload)`；
    - **全部 3 处收尾回退**（`finalizeNodeDragInPlace`、`.ended`/`.cancelled` 的 `?? session.nodeDragPayload`、以及 `.ownedButGeometryUnavailable` 分支）统一传入 `session.nodeDragPayload` 给 `finalizeAndCommit(owner:payload:)`（绝不消费计算属性 `session.nodeDragCurrent`），按 `.single` 调 `updateDrawingAnchor`、`.all` 调 `updateDrawingAnchors`。

- [ ] **Step 4: 运行全量 host `swift test`（含 `DrawingUndoSourceGuardTests`、`NodeDragSourceGuardTests` 与 `CycleFibTimeRulerIntegrationTests`）验证全绿**
  Run: `TMPDIR=/tmp CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache swift test --disable-sandbox --package-path ios/Contracts`
  Expected: PASS（0 failures）。

- [ ] **Step 5: 提交 Task 5**
  ```bash
  git add ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingEngine.swift \
    ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingSession.swift \
    ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingNodeDrag.swift \
    ios/Contracts/Sources/KlineTrainerContracts/Render/KLineRenderState.swift \
    ios/Contracts/Sources/KlineTrainerContracts/Render/RenderStateBuilder.swift \
    ios/Contracts/Sources/KlineTrainerContracts/Render/ChartContainerView.swift \
    ios/Contracts/Tests/KlineTrainerContractsTests/
  git commit -m "feat(drawing): add atomic updateDrawingAnchors, nodeless line drag and 3 proof groups"
  ```

---

### Task 6：`KLineView+Drawing` 文本零决策分发与 `DrawingTypeOverlay` 10 工具 6+4 两行布局

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/KLineView.swift:138`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/KLineView+Drawing.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/DrawingTypeOverlay.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawDrawingsDispatchTests.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Render/DrawingTapHitShieldTests.swift:873-916`

- [ ] **Step 1: 更新 `DrawingTapHitShieldTests` 10 工具两行布局/屏蔽/样式实例化断言 & 新增 `DrawDrawingsDispatchTests` 三工具绘制断言（`#if canImport(UIKit)` 测试体在 Task 7 Catalyst 门真实跑通）**
  - `DrawingTapHitShieldTests`：更新原 P2a 单行断言为 6+4 紧凑两行（`intrinsicImage.size.width <= 374`、`height <= 86` 在 `374pt`/`414pt` 成立、10 图标 `accessibilityLabel` 可达、展开态下面板屏蔽罩完整拦截），并加 `DrawingTypeOverlay` + `DrawingStyleParams` 对 `.cycle`/`.fib`/`.timeRuler` 的实例化与面板禁/启用断言；
  - `DrawDrawingsDispatchTests`：测 `.cycle`（晕圈非蓝 + 句柄 + 序号文字）、`.fib`（晕圈非蓝 + 偏移文字）、`.timeRuler`（横尺 + 端标 + `"\(N) 根 ≈ \(M) 天"` 文本）。

- [ ] **Step 2: 更新 `KLineView.swift`、`KLineView+Drawing.swift` 与 `DrawingTypeOverlay.swift`**
  - `KLineView.swift:138` 透传 `timeRulerDays: renderState.timeRulerDays`。
  - `KLineView+Drawing.swift` `drawDrawings` 增加 `timeRulerDays: [DrawingID: Int] = [:]`，为 `.cycle`/`.fib`/`.timeRuler` 机械绘制纯排版结果（均先过 `DrawingLabelLayout.sanitizedFontSize`）。
  - `DrawingTypeOverlay.swift` 按 **6A** 改为 `VStack(alignment: .leading, spacing: 6)`（Row 1: 6 钮；Row 2: 4 钮 + 裸 `Spacer()` + `⇅` `32×32pt`；`toolButton(_ t:)` 完整保留 `DrawingInteractionUISourceGuardTests` 与 `DrawingStylePanelSourceGuardTests.mirrorFlipsOnlyTwoBlocks` 必需字面量；新增 3 个 Canvas 图标与中文无障碍标签）。

- [ ] **Step 3: 运行 host `swift test` 编译与源码守卫检查（UIKit 实跑见 Task 7 Catalyst 门）**
  Run: `TMPDIR=/tmp CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache swift test --disable-sandbox --package-path ios/Contracts`
  Expected: PASS（host 侧全绿含 `DrawingStylePanelSourceGuardTests` / `DrawingInteractionUISourceGuardTests`；`#if canImport(UIKit)` 测试体将在 Task 7 Mac Catalyst 门真正执行并核对通过）。

- [ ] **Step 4: 提交 Task 6**
  ```bash
  git add ios/Contracts/Sources/KlineTrainerContracts/Render/KLineView.swift \
    ios/Contracts/Sources/KlineTrainerContracts/Render/KLineView+Drawing.swift \
    ios/Contracts/Sources/KlineTrainerContracts/UI/DrawingTypeOverlay.swift \
    ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawDrawingsDispatchTests.swift \
    ios/Contracts/Tests/KlineTrainerContractsTests/Render/DrawingTapHitShieldTests.swift
  git commit -m "feat(drawing): wire UIKit label dispatch and 10-tool 6+4 DrawingTypeOverlay"
  ```

---

### Task 7：三项 iOS 验证门、Catalyst 基线同步、并行隔离审计与 L2 Pre-PR Review

**Files:**
- Modify: `.github/scripts/catalyst-uikit-baseline.txt`
- Modify: `.github/scripts/catalyst-total-baseline.txt`
- Modify: `.github/scripts/fixtures/pass-main-current.log`（如需要同步）
- Modify: `.github/scripts/fixtures/all-passed.tests.json`（如需要同步）
- Modify: `.github/scripts/catalyst-gate.test.sh`（如需要同步）

- [ ] **Step 1: Host `swift test` 冷构建全绿验证**
  ```bash
  rm -rf ios/Contracts/.build
  TMPDIR=/tmp CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache swift test --disable-sandbox --package-path ios/Contracts
  ```
  Expected: exit 0，0 failures。

- [ ] **Step 2: Mac Catalyst `xcodebuild test`、基线同步与双闸门验证**
  - 用独立 `mktemp -d` 运行 `xcodebuild test -scheme KlineTrainerContracts-Package -destination 'platform=macOS,variant=Mac Catalyst' -only-testing:KlineTrainerContractsTests -derivedDataPath "$CATALYST_DD" -resultBundlePath /tmp/catalyst-p2b.xcresult 2>&1 | tee /tmp/catalyst-p2b.log`。
  - 使用 `python3 .github/scripts/uikit-expected-tests.py > .github/scripts/catalyst-uikit-baseline.txt` 同步 UIKit 基线，按实测总数更新 `.github/scripts/catalyst-total-baseline.txt`、夹具及 `catalyst-gate.test.sh`。
  - 运行 `bash .github/scripts/catalyst-gate.sh /tmp/catalyst-p2b.log` 与 `bash .github/scripts/catalyst-gate.test.sh`，确认均 `GATE PASS` / exit 0（含 `DrawingTapHitShieldTests` / `DrawingLayoutInvariantTests` / `DrawDrawingsDispatchTests` 全跑全过）。

- [ ] **Step 3: iOS App `build-for-running` 验证**
  ```bash
  APP_DD=$(mktemp -d)
  xcodebuild build -project ios/KlineTrainer/KlineTrainer.xcodeproj -scheme KlineTrainer -destination 'generic/platform=iOS Simulator' -derivedDataPath "$APP_DD" CODE_SIGNING_ALLOWED=NO 2>&1 | tee /tmp/app-build-p2b.log
  grep -F "** BUILD SUCCEEDED **" /tmp/app-build-p2b.log
  ```

- [ ] **Step 4: 并行隔离核查与提交基线同步**
  - 检查 `git diff --name-only origin/main..HEAD`：零禁止路径，且 `CONTRACT_VERSION == "1.16"`、`user_version == 8`。
  - 提交 `.github/scripts/` 基线更新（`chore(ci): sync Catalyst baselines for P2b`）。

- [ ] **Step 5: 独立 L2 Pre-PR Review（`Review Routing V1.7.1`）与最终汇报**
  - 使用 `omp`（`opencode-go/glm-5.3` / `high`、`--no-tools --tools read,grep,glob`）审查完整分支 diff（`origin/main..HEAD`）、Spec D175–D183 兑现度与三门禁实测证据；如有问题修复并重跑受影响门禁直至 `PASS`。
  - 清理临时 `/tmp` 产物，不推送不擅自建 PR，向用户汇报完整提交清单、三门实测结果与 L2 Pre-PR Review `PASS` 记录，等待确认后推分支开 PR。
