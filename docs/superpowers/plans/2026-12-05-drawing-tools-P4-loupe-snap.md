# 画线工具 P4：局部放大镜（Loupe）+ K 线高低点磁吸 + 网格量化 — 实施计划

- **对应 Spec**：[2026-12-05-drawing-tools-P4-loupe-snap-design.md](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/确认项目进度-2/docs/superpowers/specs/2026-12-05-drawing-tools-P4-loupe-snap-design.md)（已通过 L2 Spec Review 并获用户批准）
- **分支**：`feat/drawing-p4-loupe-snap`（基于 `origin/main` `7e39d80c`）
- **状态**：已通过 L2 Plan Review（TDD 实施中）
- **约束红线**：零 SQLite 迁移（`PRAGMA user_version == 8`）、零 `CONTRACT_VERSION` 变更（`"1.17"`）、零 `Sources/` 编译警告（`catalyst-gate.sh` G4）、严禁触碰并行隔离禁区（Track D / Settings / Settlement / QMT / CI workflows）。

---

## 一、文件变更全景表

| 文件路径 | 变更类型 | 核心职责（对应 Spec） |
|---|---|---|
| `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingDragSnap.swift` | 新建 | D192：`DrawingSnapKind`、`DrawingSnapMatch`（`吸附 H/L %.2f`）、`DrawingLoupeFocus`、`ResolvedNodeDrag`、5pt 垂直步进量化 `quantizeVerticalTranslation`、无状态 2D `<= 12pt` K 线 H/L 磁吸 `nearestHighLowSnap` |
| `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingNodeDrag.swift` | 修改 | D192：保留既有 `anchorDelta` / `draggedAnchor` / 5 参 `computePayload` 不变，新增 `resolvePayload(...)` 统一处理全部 `NodeDragMode` 与 `DrawingToolType`（`.singleAnchor` / `.timeRulerHorizontal` / `.textTail` / `.textTranslate` / `.cycle` / `.fib`）及 D134d/D137 兜底 |
| `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingLoupeGeometry.swift` | 新建 | D194：`DrawingLoupeState`、`DrawingLoupeLayout.loupeFrame(...)`（上拖下置/下拖上置、`left/right=6`, `top=16`, `bottom=3`）、`zoomedMapper(...)`（`2.2x` 精确居中 `(focalCandleIndex, focalPrice)`）、`buildState(...)` |
| `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingSession.swift` | 修改 | D193：`public init(snapEnabled: Bool = true)`、`snapEnabled`（`@Observable`）、`@ObservationIgnored nodeDragQuantizedCandleDelta` / `activeLoupeState` / `loupeObserverToken` / `loupeObserver`；`internal` mutators；在既有 `endNodeDrag()` 及 `discardPendingAnchors()` / `deactivate()` 统一清零（保持 G13/G15 与无 `public func` 守卫） |
| `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingEditRouter.swift` | 修改 | D193：新增 `snapToggleEnabled(engine:)` 与 `setSnapEnabled(_:engine:)`，函数体内显式含 `nodeDragInFlight(` 与 `session.setSnapEnabled(`（满足 G14） |
| `ios/Contracts/Sources/KlineTrainerContracts/Render/DrawingLoupeView.swift` | 新建 | D194（`#if canImport(UIKit)`）：`DrawingLoupeCanvasView`（60fps UIKit 直绘，`2.2x` 裁剪重绘主图蜡烛/MA66/BOLL/同周期画线/预览/节点/网格/`局部放大` & `吸附 H/L` 徽章，`isUserInteractionEnabled = false`）+ `DrawingLoupeHostView`（token 化观察绑定） |
| `ios/Contracts/Sources/KlineTrainerContracts/Render/ChartContainerView.swift` | 修改 | D192/D194：`handleNodeDrag` 切换至 `DrawingNodeDrag.resolvePayload`，驱动 `nodeDragPayload` / `nodeDragQuantizedCandleDelta` / `activeLoupeState`（保持 `nodeDragTranslationX` 对 `NodeDragCandidateTests` 兼容与现有三分支结构） |
| `ios/Contracts/Sources/KlineTrainerContracts/UI/DrawingSnapPopover.swift` | 新建 | D195（`#if canImport(UIKit)`）：独立「吸附」紧凑浮层与透明全屏点空白收起遮罩（`#34C759` 绿色开关，`AppPalette` 明暗适配） |
| `ios/Contracts/Sources/KlineTrainerContracts/UI/DrawingModeBar.swift` | 修改 | D195：保持 `DrawingBottomBar` 严格 5 `Button`；🔒 改造为短按 `lockEnabled` 门控 + 暗化样式 + `.simultaneousGesture(LongPressGesture(minimumDuration: 0.4))`（含 `suppressNextLockTap` 防松手误触）+ `.disabled(!lockEnabled && !snapToggleEnabled)` |
| `ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingView.swift` | 修改 | D194/D195：绑定 `@State snapMenuPresented`、`DrawingBottomBar` 长按回调、`DrawingSnapPopover` 定位与点空白收起；`ChartPanelsContainer` 于 `.accessibilityIdentifier("chartPanels")` **之后**挂载 `DrawingLoupeHostView`；于 `.onChange(of: globalTickIndex)` 之后与 `drawingModeActive`（无 `if`）安全收敛 `snapMenuPresented` |
| `ios/Contracts/Tests/.../Drawing/DrawingDragSnapTests.swift` | 新建 | Task 1 TDD：网格量化、`nearestHighLowSnap`、D134d/D137、`resolvePayload` 全模式路由 |
| `ios/Contracts/Tests/.../Drawing/DrawingLoupeGeometryTests.swift` | 新建 | Task 2 TDD：对面板矩形、`2.2x` `zoomedMapper` 居中、`DrawingSession` P6 hook / observer token / 清理、`DrawingEditRouter` 吸附门控 |
| `ios/Contracts/Tests/.../Render/DrawingLoupeIntegrationTests.swift` | 新建 | Task 5（`#if canImport(UIKit)`）：`ChartContainerView.handleNodeDragForTesting` 端到端触发/不触发/脱吸/清理/锁定拒拖与 `ChartPanelsContainer` 隐藏零扰动 |
| `ios/Contracts/Tests/.../ChartEngine/NodeDragSourceGuardTests.swift` | 修改 | D196：更新 G14 白名单 `10+5` → `11+7`（因 `setSnapEnabled` 同时命中 `writes` 与 `*Enabled` 后缀扫描，纳入 `setSnapEnabled` / `snapToggleEnabled` / `"session.setSnapEnabled("`） |
| `ios/Contracts/Tests/.../Render/DrawingInteractionUISourceGuardTests.swift` | 修改 | D196：更新 `bottomBarHasExactlyFiveKeys` 锁定/长按吸附门控断言，新增 `trainingViewWiresSnapToRouter` |
| `.github/scripts/catalyst-uikit-baseline.txt` | 按实测同步 | Task 5 新增 UIKit 集成测试后，重跑 `python3 .github/scripts/uikit-expected-tests.py` 同步基线以满足 `catalyst-gate.test.sh` |
| `.github/scripts/catalyst-total-baseline.txt` | 按实测按需微调 | 若新增测试使 Catalyst 总数超出 `2337 ± 30` 上限时同步实测基线 |

---

## 二、分步 TDD 任务与验证命令

### Task 1：纯函数网格量化与 K 线 H/L 无状态磁吸（`DrawingDragSnap.swift` + `DrawingNodeDrag.swift`）
1. **Red**：先写 `DrawingDragSnapTests.swift`，覆盖：
   - `quantizeVerticalTranslation`（`0`、`|dy|<2.5 -> 0`、`±2.5 -> ±5`、`7.4 -> 5`、`7.6 -> 10`、`NaN/Inf -> 0`）；
   - `nearestHighLowSnap`（`<= 12pt` 2D 欧氏距离命中、`open`/`close` 排除、精确 `<` + `(candleIndex asc, .high > .low)` 确定性破平局、`badgeText == "吸附 H/L %.2f"`、`> 12pt` 脱吸后再靠近重吸、`startIndex` offset 对齐、reveal 安全不超 `visibleCandles` 范围、空蜡烛/非有限值/零尺寸 fail-closed）；
   - `DrawingNodeDrag.resolvePayload`：
     - 磁吸落点 `candidatePoint` 精确派生契约（无隐式歧义）：对于有具体时间锚点的节点（`.singleAnchor` 非 `.horizontal` / `.timeRulerHorizontal` / `.textTail`），使用 `CGPoint(x: mapper.indexToX(baseAnchor.candleIndex) + translation.x, y: mapper.priceToY(baseAnchor.price) + translation.y)`；对于 `.horizontal`（其 `.straight` 子型锚点 `candleIndex` 可远离手指），使用 `CGPoint(x: owner.grabPoint.x + translation.x, y: mapper.priceToY(baseAnchor.price) + translation.y)`（单测可通过 `owner.grabPoint` 精确控盘）；
     - `translation == .zero` 零改价但正确产出（或对 `.fib`/`.textTranslate` 不产出）`loupeFocus`；
     - `translation.y == 0 && snapEnabled == true` 保持 `base.price` 逐位不变且 `snapMatch == nil`（D134d）；
     - `0 < |translation.y| < 2.5` 死区不动、`>= 2.5` 等距 `5pt`；
     - `.horizontal` 仅换 `price` + 保留 `anchorDelta.index` + `focalIndex = nearestIndex(forX:)`；其余 6 种 `.singleAnchor` 工具双改 `candleIndex` + `price` + D137 `producesRealNode` 失败回退；
     - `.timeRulerHorizontal` `5pt` 量化 + H/L 磁吸（拒与另一端同柱）+ `tool.isVisible` + 焦价为 `syncedPrice`；
     - `.textTail` `textTailProducesReal`/`clampTextTail`；`.textTranslate` 与 `.fib` 不出 `loupeFocus`/`snapMatch`；
     - `.cycle`（`.cycleSpacing` / `.translateAll`）出 `quantizedCandleDelta` + `showCycleVerticalGuide == true` + `focalPrice = (min + max) * 0.5`，不出 `snapMatch`。
   - 运行预期失败：`cd ios/Contracts && swift test --filter DrawingDragSnapTests`。
2. **Green**：
   - 实现 `DrawingDragSnap.swift`（`import Foundation`, `import CoreGraphics`）；
   - 在 `DrawingNodeDrag.swift` 新增 `resolvePayload(...)`（不修改既有 `anchorDelta`/`draggedAnchor`/`computePayload`）；
   - 验证通过：`cd ios/Contracts && swift test --filter "DrawingDragSnapTests|DrawingNodeDragGeometryTests"`。

### Task 2：放大镜几何映射与 `DrawingSession` / `DrawingEditRouter`（`DrawingLoupeGeometry.swift` + `DrawingSession.swift` + `DrawingEditRouter.swift` + G14）
1. **Red**：先写 `DrawingLoupeGeometryTests.swift`，覆盖：
   - `DrawingLoupeLayout.loupeFrame` 上拖下置（`bottomInset=3`）、下拖上置（`topInset=16`）、左右缩 `6pt`、退化尺寸返回 `.zero`；
   - `DrawingLoupeLayout.zoomedMapper` 验证 `2.2x` 步距/价域、`focalCandleIndex -> midX`、`focalPrice -> midY`（`<= 1pt`）及非有限/零跨度 fail-closed；
   - `DrawingSession` 默认 `snapEnabled == true`、`init(snapEnabled: false)` P6 注入、observer token 防旧 dismantle 误清、`endNodeDrag()` / `deactivate()` / `discardPendingAnchors()` / `restoreDrawingSessionAfterPeriodChange()` 全部清空 `activeLoupeState` 与 `nodeDragQuantizedCandleDelta`；
   - `DrawingEditRouter.snapToggleEnabled`（无选中时为 `true`，拖动中为 `false`，退出画线为 `false`）与 `setSnapEnabled` 门控。
   - 运行预期失败：`cd ios/Contracts && swift test --filter DrawingLoupeGeometryTests`。
2. **Green**：
   - 创建 `DrawingLoupeGeometry.swift`；
   - 更新 `DrawingSession.swift`（`init(snapEnabled: Bool = true)`、无 `public func`、保持 G13/G15 精准 2 处）；
   - 更新 `DrawingEditRouter.swift`（两新方法体内显式含 `nodeDragInFlight(` 与 `session.setSnapEnabled(`）；
   - 更新 `NodeDragSourceGuardTests.swift` G14 白名单（`10+5` → `11+7`：`writes` 纳入 `setSnapEnabled`，`enabled` 纳入 `snapToggleEnabled` 与 `setSnapEnabled`；两者均字面含 `nodeDragInFlight(`）；
   - 验证通过：`cd ios/Contracts && swift test --filter "DrawingLoupeGeometryTests|DrawingSessionSourceGuardTests|NodeDragSourceGuardTests"`。

### Task 3：放大镜 UIKit 画布与 `ChartContainerView` 拖动联动（`DrawingLoupeView.swift` + `ChartContainerView.swift`）
1. 创建 `DrawingLoupeView.swift`（`#if canImport(UIKit)`）：
   - `DrawingLoupeCanvasView` 裁剪渲染圆角 `12pt` 边框（磁吸时高亮绿）、背景与阴影（`AppPalette`）、`11pt` 垂直/`1 candle` 水平网格、`MainChartLayout` 主图蜡烛/MA66/BOLL、同周期画线与拖动预览（`.cycle` 用量化后索引预览线渲染，确保放大镜内不悬浮在未量化位置）、节点与十字磁吸标记、左上角 `局部放大` 与右上角 `吸附 H/L %.2f` 胶囊，全程 `isUserInteractionEnabled = false`；
   - `DrawingLoupeHostView` 通过 `UUID` token 注册/注销 `session.loupeObserver` 直连 `setNeedsDisplay()`。
2. 更新 `ChartContainerView.swift` `handleNodeDrag`：
   - `.began`/`.changed`/`.ended,.cancelled` 调用 `DrawingNodeDrag.resolvePayload(...)`；
   - `.began`/`.changed` 写入 `nodeDragQuantizedCandleDelta` 与 `activeLoupeState`（其中 `DrawingLoupeState.visibleCandles` 直接共享 `ArraySlice` 零全数组拷贝，仅拷贝小规模当前同周期 `drawings` 快照；保留 `nodeDragTranslationX` 原语义保 `NodeDragCandidateTests` 绿灯）；
   - `.ended,.cancelled` 经 `finalizeAndCommit` -> `endNodeDrag()` 自动清空放大镜再提交。
3. 验证（Host 阶段可编译无语法错误；因 `ChartContainerView.swift` / `DrawingLoupeView.swift` 受 `#if canImport(UIKit)` 门控，其真实编译与运行验证由 Task 5/6 的 Mac Catalyst 与 iOS Simulator 承担）：
   `cd ios/Contracts && swift test --filter "NodeDrag|DrawDrawings"`。

### Task 4：底栏 🔒 长按弹出「吸附」开关与 `TrainingView` 接线（`DrawingSnapPopover.swift` + `DrawingModeBar.swift` + `TrainingView.swift` + UI 守卫）
1. 新建 `DrawingSnapPopover.swift`（弹出开关 + `#34C759` + 点空白透传关闭 scrim）；
2. 修改 `DrawingModeBar.swift`：🔒 短按守 `lockEnabled`（保留 `.opacity` 禁用灰态），长按 `0.4s` `.simultaneousGesture` 守 `snapToggleEnabled` 并用 `suppressNextLockTap` 防松手触发短按，`.disabled(!lockEnabled && !snapToggleEnabled)`，保持 `DrawingBottomBar` 精确 5 `Button`；
3. 修改 `TrainingView.swift`：
   - `ChartPanelsContainer` 于 `.accessibilityIdentifier("chartPanels")` **及 `DrawingTextInputBar` overlay 之后**挂载 `DrawingLoupeHostView(...).allowsHitTesting(false)`（确保 z-order 真正处于 `DrawingStylePanel` 与 `DrawingTextInputBar` 之上，且完全不触碰 `DrawingStylePanelSourceGuardTests.callSiteMeasuresBeforePadding` 切片）；
   - `showsTradeButtons` 底栏接 `DrawingBottomBar` 长按 + `DrawingSnapPopover`；
   - `drawingModeActive` `.onChange` 末尾追加无条件 `snapMenuPresented = false`（无 `if`）；`nodeDragOwner != nil` 与切周期清理置 `.onChange(of: globalTickIndex)` **之后**；
4. 更新 `DrawingInteractionUISourceGuardTests.swift` 并运行：
   `cd ios/Contracts && swift test --filter "DrawingInteractionUISourceGuardTests|DrawingStylePanelSourceGuardTests|TrainingViewShellSourceGuardTests|DrawingBottomBarHeightTests"`。

### Task 5：端到端 UIKit/Catalyst 集成测试与基线核对
1. 新增 `DrawingLoupeIntegrationTests.swift`（`#if canImport(UIKit)`，遵循 `@Test("...")` 规范兼容 `uikit-expected-tests.py`），验证：
   - `ChartContainerView.handleNodeDragForTesting` 在 9 类节点与 `.cycle`/`.fib`/`.textTranslate` 下对 `activeLoupeState`、`snapMatch`、`.ended`/`.cancelled` 归零的完整联动；
   - `locked == true` 拒拖不弹出放大镜；
   - `DrawingLoupeHostView` 在 `activeLoupeState == nil` 保持 `isHidden == true`。
2. 同步 Catalyst 门控基线：
   - 若新增了 `#if canImport(UIKit)` 测试，执行 `python3 .github/scripts/uikit-expected-tests.py > .github/scripts/catalyst-uikit-baseline.txt` 同步 UIKit 期望基线（确保 `catalyst-gate.test.sh` F1 通过且生产 G8 覆盖新增用例）；
   - 运行 Catalyst 测试核对实际用例总数，若超出 `2337 ± 30` 则同步更新 `.github/scripts/catalyst-total-baseline.txt`。

### Task 6：全量验证门禁
1. `cd ios/Contracts && swift test`
2. Mac Catalyst `xcodebuild test` + `bash .github/scripts/catalyst-gate.sh /tmp/catalyst-build.log` + `bash .github/scripts/catalyst-gate.test.sh`
3. iOS Simulator `xcodebuild build`（`generic/platform=iOS Simulator`, `CODE_SIGNING_ALLOWED=NO`）
4. `./scripts/quality-check.sh --swift --incremental --base origin/main --enforce-mode lint` 与 `./scripts/quality-check.sh --swift`
5. `git diff --name-only origin/main` 并行隔离与 zero-schema 复核。

### Task 7：独立 L2 Pre-PR Review 与收尾
1. 通过 OMP 发起独立 L2 Pre-PR Review，修复全部阻塞性及合理问题并复验门禁至 `PASS`；
2. 更新本文档评审记录与验收清单状态，清理临时文件，向用户报告验证结果（不自动 push/创建 PR）。

---

## 三、中文验收清单（逐项对表核验）
- [x] **D192 量化与磁吸**：垂直 `5pt` 线性增量无往返漂移（`|dy|<2.5pt` 与 `dy==0` 逐位零漂移）；纯横拖 `translation.y == 0` 免疫 H/L 磁吸改价；可见已揭示 K 线 `high/low` `<= 12pt` 无状态 2D 吸附（`吸附 H/L %.2f`）；`.cycle` 仅 1 根 K 线横向量化不磁吸；`.fib` 与 `.textTranslate` 不触发放大镜与磁吸；D137 `producesRealNode` / `textTailProducesReal` / `tool.isVisible` 兜底完备。
- [x] **D193 会话与门控**：`DrawingSession.init(snapEnabled: Bool = true)` 为 P6 预留；`DrawingSession` 无 `public func`，G13/G14/G15 全绿；松手/取消/多指打断/退画线/切周期后 `activeLoupeState == nil`。
- [x] **D194 放大镜几何与 60fps 渲染**：`.upper` 拖贴 `.lower` 底、`sourcePanel == .lower` 拖贴 `.upper` 顶（`left/right=6`, `top=16`, `bottom=3`）；`2.2x` 居中对齐 `(focalCandleIndex, focalPrice)`；仅复用主图要素与预览画线（含 `timeRulerDays` 透传）；UIKit 直绘零手势拦截；`ChartPanelsContainer` `.accessibilityIdentifier("chartPanels")` 之前切片零破坏。
- [x] **D195 长按开关**：底栏严格保持 5 键；未选中/短按禁用态时仍可长按 🔒 打开 `#34C759` 「吸附」开关且松手不误触短按（`DragGesture(minimumDistance: 0).onEnded` 抬手复位）；点空白/进拖动/退画线/进 tick 自动收起；遵守 D19 不提前暴露复盘 6 键栏。
- [x] **D196 全量门禁**：Host `swift test`、Mac Catalyst `xcodebuild test` + `catalyst-gate.sh` + `catalyst-gate.test.sh`、iOS Simulator `xcodebuild build`、`quality-check.sh --swift` 全通，隔离禁区零触碰。

---

## 四、独立评审记录（L2 Plan Review & Pre-PR Review）

| 阶段 | 轮次 | 评审层级 | 请求模型 | 实测模型 | 结论 | 关键发现与处置 |
|---|---|---|---|---|---|---|
| Plan Review | R1 | L2 | `opencode-go/glm-5.3` (`high`) | `opencode-go` / `glm-5.3` | `CHANGES_REQUIRED` | 43 次（`grep: 11`, `read: 32`），0 错误；发现 M1（G14 `setSnapEnabled` 同步命中 `*Enabled` 后缀应为 `11+7`）、M2（漏同步 `.github/scripts/catalyst-uikit-baseline.txt`）及 5 项 Minor（`DrawingTextInputBar` 之后挂载 z-order、`candidatePoint` 精确派生、UIKit 门控覆盖范围标注等），已全部修正落入 Spec/Plan |
| Plan Review | R2 | L2 | `opencode-go/glm-5.3` (`high`) | `opencode-go` / `glm-5.3` | **`PASS`** | 15 次（`read: 8`, `grep: 7`），0 错误；验证 M1 (`11+7`)、M2 (`catalyst-uikit-baseline.txt`) 及全部 Minor 已闭合；另注顺手更新 `@Test` 展示名与 `engineWriteAPILiterals` 注释 |
| Pre-PR Review | R1 | L2 | `opencode-go/glm-5.3` (`high`) | `opencode-go` / `glm-5.3` | **`PASS`** | 46 次（`read: 34`, `grep: 12`），0 错误；指出 M1（`DrawingModeBar` 长按 `@GestureState` 0.4s 复位时序隐患）及 Minor 1/2/3/5（`timeRulerDays` 透传、shadow 属性移至 `didSet`/`layoutSubviews`、`loupeFrame` `height.isFinite` 守卫、`applyPayload` 互引），已全部修复并重跑全量门禁复验 |
