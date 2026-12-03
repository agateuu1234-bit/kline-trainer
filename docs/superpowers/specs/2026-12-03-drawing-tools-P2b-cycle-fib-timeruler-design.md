# K-Line Trainer · iOS 画线工具 P2b（周期线 / 斐波那契 / 时间尺 + 无节点拖线交互）设计 Spec

- **日期**：2026-12-03
- **分支 / 基线**：`drawing/p2b-cycle-fib-timeruler`（基于 `origin/main` = `94a36e9c`，已含 P2a `e7fb01d1` 与 PR #224 `7bc3b00e`）
- **治理与工作流**：遵循仓库根 [README.md](../../../README.md) 现行规范（`Workflow Routing V1.0.0`、`Review Routing V1.7.1`、`Superpowers`）；历史 spec 中的已退役流程（`AGENTS.md`/`CLAUDE.md`/三 Hat `SIGNOFF`/`codex-attest.sh` 等）仅作历史保留，不适用本片。按 `Workflow Routing V1.0.0` 分级为 **W3 — Full**（先设计对齐 → Spec + L2 Spec Review → Plan + Plan Review → TDD 实施 → 全量验证 → Pre-PR Review）。
- **上游参考**：
  - 母 Spec：[2026-07-04-drawing-tools-expansion-design.md](2026-07-04-drawing-tools-expansion-design.md)（§3.1 样式矩阵、§5.7–§5.9 三工具、§6 节点、§7 选中/锁定/撤销、§14 手势）
  - 可视化参考：[2026-07-03-drawing-tools-expansion.html](../mockups/2026-07-03-drawing-tools-expansion.html)（SVG `#ic-period` / `#ic-fibnum` / `#ic-timescale` 与 10+ 工具两行排布）
  - P2a Spec：[2026-12-02-drawing-tools-P2a-golden-wave-design.md](2026-12-02-drawing-tools-P2a-golden-wave-design.md)（D167–D174：含 D174 真机 `.draw` 直拖选中线与 `.cycle` 桩清理基线）
- **契约与 Catalyst 基线**：
  - `Models.CONTRACT_VERSION = "1.16"`、`PRAGMA user_version = 8`（**零迁移、零 bump**）
  - `origin/main` 基线：`.github/scripts/catalyst-total-baseline.txt = 2180`，`.github/scripts/catalyst-uikit-baseline.txt = 126` 行（实施阶段按新增测试比例同步刷新，并走 `catalyst-gate.test.sh`）

---

## §0 概览、已核实代码事实与用户拍板决策

### 0.1 已核实代码库事实

1. `Models.swift:36-41` 已声明 `.cycle` / `.fib` / `.timeRuler` 枚举值（`DrawingToolType.allCases.count == 13`），`Models.swift:46` 的 `DrawingToolType.implemented` 当前为 7 个（含 P2a `.golden` / `.wave`）。
2. `DrawingNodeGeometry.swift:31-35` 当前 `toolsWithNodes == DrawingToolType.implemented`（7 个），注释已预留 P2b 将打破该等式。
3. `DrawingStyleAvailability.swift` 以 `styleRules` 字典作为样式矩阵唯一真相（当前 7 键，6 处 `styleRules[` 查表点受 `DrawingToolStyleMatrixGuardTests` 守卫）。
4. `ChartGestureArbiter.swift` 对 `.select`/`.draw` 一视同仁执行 D32 单指平移 / 竖甩切周期 / 双指缩放；节点拖动仅由 `ChartContainerView.captureNodeDragCandidate` 在起手命中且满足 `DrawingEditRouter.nodeDragPreconditions`（含 D174 放开的 `.draw && pendingAnchors.isEmpty && !isPolylineDraftActive`）时接管。
5. `DrawingSession.swift` 用可观察 `nodeDragOwner` 驱动按钮置灰与生命周期，用 `@ObservationIgnored nodeDragCurrent` 承载高频拖动帧数据（受 `NodeDragSourceGuardTests` G14/G15 守卫）。
6. `TrainingEngine.swift:1291-1325` 的 `updateDrawingAnchor` 通过 6 道显式守卫（⓪`flow.mode != .review`、①非空且唯一 id、②`!old.locked`、②b`isEditableToolType`、③无未知未来字段/枚举、④`anchors.indices.contains`、⑤同周期 `anchor.period == old.period`、⑥D80 未变短路返回 `true`）并调用 `recordDrawingUndoDelta(.replaced(before: old, after: updated, at: i))` 与 `drawingsRevision += 1`；全引擎 `drawings` 写入门受 `DrawingUndoSourceGuardTests`（当前 12 处写入点）与 U-G5（`performDrawingAction` 全仓**恰好 1 处**调用，位于 `DrawingEditRouter.applyPanelStyleMutation`）严格守卫；尚无原子多锚更新 API。
7. 15 个现有测试文件及源码测试中借用 `.cycle` 作为“未实现工具桩”（P2a 时仅剩 `.cycle` / `.text` 可选），P2b 使 `.cycle` 落地后须统一迁往仅剩的未实现工具 `.text`。

### 0.2 已确认设计拍板清单（Option A 全采纳）

| 决策项 | 确认结论 |
|---|---|
| **1a-A** 无节点区域底色 | `.cycle` / `.fib` 仅画纯竖线，**不画**线间背景底色（与 `hitTest` 严格一致）。 |
| **1b-A** 无节点选中态反馈 | D108 显式命名例外（**绝不用蓝线**）：选中后所有可见竖线叠加同色柔光晕圈（`lineWidth + 5pt, alpha: 0.22`）；`.cycle` 额外在第 2 根可见竖线（`k == 1`）中点 `(secondLine.x, frame.midY)` 绘制自适应前景色双向拖动标记（`◂\|▸`）。未选中态像素不变。 |
| **2a-A** 周期线标注语义 | `labelMode == .show` 时按**周期序号** `0, 1, 2, 3...` 标注（`p1` 为 `0`，`p2` 为 `1`；若 `p2` 在 `p1` 左侧则向左延伸仍依次标 `0, 1, 2, 3...`）。 |
| **2b-A** 斐波那契序列与标注 | 自锚点 0 向右按去重数列 `0, 1, 2, 3, 5, 8, 13, 21, 34, 55, 89...` 动态延展至主图右缘；`labelMode == .show` 标该数列偏移整数；显式暴露 `triggersLoupeOnDrag = false` 元数据供 P4 消费。 |
| **2c-A** 周期线 `step == 0` 退化 | 初始创建两锚同根（`step == 0`）按 **fail-closed** 处理（`visibleGeometry == nil` 不渲染、不可命中）。拖第 2 根跨过 `a0` 时自动翻转方向；若落在 `a0` 上则钳位至同侧/可视界内最近合法邻居，保证不归零消失。 |
| **3a-A** 时间尺根数 `N` | **含首尾端点** `N = abs(idx2 - idx1) + 1`（最小合法 `N >= 2`；同根 `idx1 == idx2` fail-closed `visibleGeometry == nil`）。 |
| **3b-A** 时间尺天数 `M` | **整数天数**（不带小数）：在 `RenderStateBuilder.make` 从 `engine.allCandles[period]` 取真实 `datetime` 按 `TrainingSetPeriodSemantics.shanghaiCalendar` `startOfDay` 计算自然日差值并 `max(1, abs(dayDiff))`（日内同天记 `1`，不出现 `≈ 0 天`）；越界索引回退 6 周期固定系数换算（四舍五入后 `max(1, ...)`）。展示文本：`"\(N) 根 ≈ \(M) 天"`。 |
| **3c-A** 时间尺水平约束 | 提交 `commitPending` 时将第 2 锚 `price` 统一对齐第 1 锚 `price` 保持水平；拖动任一端节点更新该端 `candleIndex` 并**同步更新两端 `price`**（经原子多锚 API 落盘）。 |
| **4A** `.draw` 态直拖无节点线 | 延续 P2a D174 2A：在 `.draw` 态、`pendingAnchors.isEmpty && !isPolylineDraftActive` 时，若起手命中已自动选中的未锁定 `.cycle` / `.fib` 竖线，直接拖线调整；点空白处继续正常落锚画线。 |
| **5A** 无节点拖线手势约束 | 纯横向 `deltaIdx` 更新（绝不改 `price`），严守 D32（未命中选中线/节点时走常规平移/切周期/缩放）。`.translateAll` 钳位保证**至少一条可见竖线留在主图可视区内**（允许锚 0 滑出左界外）；`.cycleSpacing` 钳位第 2 根在可视区内且 `idx != a0.candleIndex`。 |
| **6A** 10 工具类型行布局 | `DrawingTypeOverlay` 采用紧凑两行 **6+4** `VStack`（按钮 `38×30pt`，横向间距 `8pt`，行距 `6pt`；第 1 行 6 工具，第 2 行 4 工具 + `Spacer` + `⇅` `32×32pt`；总高约 `78pt`）。 |

---

## §1 详细设计（D175–D183）

### D175 · 工具注册、样式矩阵与互斥完备节点分区

1. **`Models.swift`（只改 `implemented`，不动版本号）**：
   - `DrawingToolType.implemented` 从 7 个扩至 **10 个**：
     `[.horizontal, .trend, .channel, .rect, .polyline, .golden, .wave, .cycle, .fib, .timeRuler]`。
   - `CONTRACT_VERSION` 保持 `"1.16"`；其余未实现 case 仅剩 `.text`（用户侧待 P3）以及历史占位 `.ray`、`.time`。
2. **`DrawingToolRegistry.swift`**：
   - `DrawingToolRegistry.tools` 新增 3 条注册：`.cycle: CycleLineTool()`, `.fib: FibonacciTimeTool()`, `.timeRuler: TimeRulerTool()`（共 10 个）。
3. **`DrawingStyleAvailability.swift`（`styleRules` 扩至 10 键）**：
   - **`.cycle`**：`renderableLineSubType: { _ in true }`（兼容数据，同箱体/折线）、`uiLineSubTypeEnabled: { _ in false }`（线型整排灰）、`labelModeEnabled: { mode, _ in mode == .hidden || mode == .show }`（仅 `隐藏 / 显示` 可用，`左 / 右` 灰）、`defaultLineSubType: .straight`。
   - **`.fib`**：同 `.cycle` 矩阵规则（无线型、仅 `隐藏 / 显示`）。
   - **`.timeRuler`**：`renderableLineSubType: { _ in true }`、`uiLineSubTypeEnabled: { _ in false }`、`labelModeEnabled: { _, _ in false }`（无线型、标注整块灰并归一到 `.hidden`）、`defaultLineSubType: .straight`。
   - `DrawingToolStyleMatrixGuardTests` 的 6 处 `styleRules[` 查表不变量与 `isRenderableSubType` 仅 4 文件规则全部保持不动。
4. **`DrawingNodeGeometry.swift` 互斥完备分区**：
   - 新增静态集合：
     - `public static let toolsWithNodes: Set<DrawingToolType> = [.horizontal, .trend, .channel, .rect, .polyline, .golden, .wave, .timeRuler]`（8 个）
     - `public static let toolsWithoutNodes: Set<DrawingToolType> = [.cycle, .fib]`（2 个）
   - 分区约束（由 `DrawingNodeGeometryTests` 强制校验）：
     - `toolsWithNodes.isDisjoint(with: toolsWithoutNodes) == true`
     - `toolsWithNodes.union(toolsWithoutNodes) == DrawingToolType.implemented`
   - `marks(for:mapper:)` 对 `toolsWithoutNodes` 恒返回 `[]`。

---

### D176 · `CycleLineTool`（周期线，2 锚，无节点）

- **文件**：`ios/Contracts/Sources/KlineTrainerContracts/Drawing/CycleLineTool.swift`
- **基础契约**：`toolType = .cycle`，`requiredAnchors = 2`。两锚在 `DefaultDrawingInputController.tapToAnchor` 通过 `mapper.xToIndex` 自动横向吸附 K 线中心（纵向 `price` 随点击记录但不影响垂直线全高渲染）。
- **显式 P4 元数据**：`nonisolated public static let triggersLoupeOnDrag: Bool = true`（以及实例只读属性 `public let triggersLoupeOnDrag = true`），按母 spec §9 声明 `.cycle` 在 P4 拖动期间触发放大镜（与 `FibonacciTimeTool.triggersLoupeOnDrag = false` 对称）。
- **与母 spec §5.7 偏差登记（用户拍板 2a-A）**：母 spec 原描述“最左=0，向右 1、2、3…”；经用户确认改为按**周期序号** `0, 1, 2, 3...`（`p1` 为 `0`，`p2` 为 `1`，当 `p2` 在 `p1` 左侧时向左依次延伸仍标 `0, 1, 2, 3...`）。
- **纯几何结构与 fail-closed 计算**：
  - 定义 `public enum CycleLineHitRole: Equatable, Sendable { case secondLine, otherLine }`
  - 定义 `public struct CycleLineSegment: Equatable, Sendable { public let ordinalK: Int; public let candleIndex: Int; public let x: CGFloat }`
  - 定义 `public struct CycleLineGeometry: Equatable, Sendable { public let lines: [CycleLineSegment]; public let secondLineX: CGFloat? }`
  - 提供 `nonisolated public static func visibleGeometry(drawing: DrawingObject, mapper: CoordinateMapper) -> CycleLineGeometry?`：
    1. 检查 `drawing.toolType == .cycle`、`drawing.anchors.count >= 2`、`mapper.viewport.mainChartFrame.width > 0`、`mapper.viewport.mainChartFrame.height > 0`、`mapper.viewport.geometry.candleStep > 0`。
    2. `let a0 = drawing.anchors[0].candleIndex`，`let a1 = drawing.anchors[1].candleIndex`，`let step = a1 - a0`。
    3. **退化拦截**：若 `step == 0`，返回 `nil`（fail-closed：不画、不命中）。
    4. **闭式起止推导（防大偏移无效循环）**：利用已是非钳位纯线性逆变换的 `mapper.xToIndex(mainChartFrame.minX)` / `mapper.xToIndex(mainChartFrame.maxX)` 推导左右可见索引界，仅枚举 `k >= 0` 中落在 `[mainChartFrame.minX, mainChartFrame.maxX]` 的 `x = mapper.indexToX(a0 + k * step)`（含 `k = 0` 出左/右界而后续 `k` 穿入视口的情况）。
       - 当 `k == 1` 竖线不在可视区内时 `secondLineX = nil`（不画拖动柄、`.secondLine` 角色不可命中，用户可通过拖动其它可见竖线 `.otherLine` 整体移回视口）。
       - 若结果 `lines.isEmpty`，返回 `nil`。
- **渲染规范 (`render`)**：
  1. **无底色**：不填充竖线间矩形背景（1a-A）。
  2. **选中态视觉反馈（1b-A，D108 例外，禁用蓝色）**：
     - 若 `isSelected == true`：先对 `geometry.lines` 的每条竖线以 `DrawingColorResolver.resolve(drawing.colorToken, scheme: scheme)` 转 `CGColor`、`lineWidth = HorizontalLineTool.lineWidth(forThickness: drawing.thickness) + 5.0`、`alpha = 0.22`、`lineCap = .round` 描绘竖线柔光晕圈，纵向范围 `mainChartFrame.minY...mainChartFrame.maxY`。
  3. **主体竖线**：在 `mainChartFrame` 裁剪内以解析颜色、`HorizontalLineTool.lineWidth(forThickness: drawing.thickness)`、`HorizontalLineTool.dashPattern(for: drawing.lineStyle)` 逐条描绘 `(line.x, minY) -> (line.x, maxY)`。
  4. **第 2 根竖线拖动柄**：当 `isSelected == true` 且 `let sx = geometry.secondLineX` 时，在 `(sx, mainChartFrame.midY)` 绘制双向拖动微标（`◂|▸` 胶囊底 + `DrawingNodeRenderer.inkRGBA(scheme:)` 描边与左右箭头，尺寸约 `22×16pt`，纯视觉指引，不扩大 `hitTest` 物理轮廓）。
  5. **底部序号标注**：`drawing.labelMode == .show` 时的标注由 `KLineView+Drawing.drawDrawings` 在 `tool.render` 之后按既定零决策 UIKit 分发模式调用 `DrawingVerticalLabelLayout` 绘制（见 D177 与 D178）。
- **命中与角色区分**：
  - `nonisolated public static func hitRole(drawing: DrawingObject, point: CGPoint, mapper: CoordinateMapper) -> CycleLineHitRole?`：
    - 校验 `point.y` 在 `[mainChartFrame.minY - 11, mainChartFrame.maxY + 11]` 且 `visibleGeometry(drawing:mapper:)` 非空。
    - 寻找水平距离 `abs(point.x - line.x) <= 11`（与 `DrawingNodeGeometry.hitRadius` 一致）的最近竖线（等距时优先 `ordinalK == 1`）。
    - 命中 `ordinalK == 1` 返回 `.secondLine`，其余返回 `.otherLine`；无命中返回 `nil`。
  - `hitTest(drawing:point:mapper:)` 直接返回 `Self.hitRole(drawing: point: point, mapper: mapper) != nil`（单点真相）。

---

### D177 · `FibonacciTimeTool`（斐波那契，1 锚，无节点）与 `DrawingVerticalLabelLayout`

- **文件**：`ios/Contracts/Sources/KlineTrainerContracts/Drawing/FibonacciTimeTool.swift`
- **基础契约**：
  - `toolType = .fib`，`requiredAnchors = 1`，横向吸附 K 线中心。
  - **显式 P4 元数据**：`nonisolated public static let triggersLoupeOnDrag: Bool = false`（实例同时暴露 `public let triggersLoupeOnDrag: Bool = false`），明确标注单锚及全部竖线拖动均不触发局部放大镜。
- **去重斐波那契偏移序列**：
  - 定义 `nonisolated public static func offsetsUpTo(maxOffset: Int) -> [Int]`：从 `[0, 1, 2, 3, 5, 8, ...]` 递推生成所有 `offset <= maxOffset`（去除了数学数列中第二个重复的 `1`，确保偏移 `1` 不重叠双绘，2b-A）。
  - `visibleGeometry(drawing:mapper:)`：
    - 检查 `drawing.toolType == .fib`、`!drawing.anchors.isEmpty`、合法 `mainChartFrame`。
    - 设 `a0 = drawing.anchors[0].candleIndex`；通过 `rightBoundIdx = Int(ceil(mapper.xToIndex(mainChartFrame.maxX))) + 1`（只向右延展；若 `rightBoundIdx < a0`，右缘尚在 `a0` 左侧 → 返回 `nil`）。
    - 遍历 `offsetsUpTo(maxOffset: rightBoundIdx - a0)`，保留 `x = mapper.indexToX(a0 + offset)` 在 `[mainChartFrame.minX, mainChartFrame.maxX]` 内的竖线，形成 `[FibLineSegment(offset: Int, candleIndex: Int, x: CGFloat)]`；为空则返回 `nil`。
- **渲染与命中**：
  - 无底色（1a-A）、无间距手柄；选中态叠加同色柔光晕圈（`lineWidth = HorizontalLineTool.lineWidth(forThickness: drawing.thickness) + 5.0, alpha = 0.22`，D108 例外）；主体竖线使用 `DrawingColorResolver.resolve(drawing.colorToken, scheme: scheme)`、`HorizontalLineTool.lineWidth(forThickness: drawing.thickness)` 与 `HorizontalLineTool.dashPattern(for: drawing.lineStyle)`。
  - `hitTest` 命中任一可见竖线（水平容差 `11pt`，垂直范围覆盖 `mainChartFrame` 含容差）。
  - `drawing.labelMode == .show` 的底部偏移序号同样通过 `KLineView+Drawing.drawDrawings` 调 `DrawingVerticalLabelLayout` 绘制。
- **共享竖线底部标注布局器 `DrawingVerticalLabelLayout`**：
  - 文件：`ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingLabelLayout.swift`（扩展）
  - 规则（host 可测纯函数）：
    1. 固定贴主图底部内缘：`y = mainChartFrame.maxY - bottomInset(2) - textSize.height`（若高度超出则 `nil` fail-closed）。
    2. 首选放在竖线**右侧** `x = lineX + sideGap(3)`；若右侧越界 (`x + textW > mainChartFrame.maxX`)，改放竖线左侧 `lineX - sideGap(3) - textW`（防右边界裁切且不压竖线本身）；若仍超出 `mainChartFrame` 则跳过。
    3. 水平碰撞抑制（全局不重叠）：从左到右扫描，维护所有已接纳矩形集合（含右边界翻左场景），仅当候选矩形不与**任何**已接纳矩形发生 `minClearance(4pt)` 水平膨胀交叠时才接纳（**不挪位篡改对应竖线归属**）。

---

### D178 · `TimeRulerTool`（时间尺，2 锚，有节点）与 `TimeRulerMetrics`

- **文件**：
  - `ios/Contracts/Sources/KlineTrainerContracts/Drawing/TimeRulerTool.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/Drawing/TimeRulerMetrics.swift`
- **基础契约**：
  - `toolType = .timeRuler`，`requiredAnchors = 2`，**有节点**（加入 `DrawingNodeGeometry.toolsWithNodes`）。
  - 两端点横向经 `mapper.xToIndex` 吸附 K 线中心，纵向保留用户点击价位并强制两端等高（见 D179 3c-A）。
- **几何结构 `TimeRulerGeometry`**：
  - `nonisolated public static func visibleGeometry(drawing: DrawingObject, mapper: CoordinateMapper) -> TimeRulerGeometry?`：
    - 检查 `drawing.toolType == .timeRuler`、`drawing.anchors.count >= 2`、合法 `mainChartFrame`。
    - `a0.candleIndex == a1.candleIndex` → **fail-closed 返回 `nil`**（有效时间尺 `N >= 2`）。
    - 取水平度量线价位 `let price = drawing.anchors[0].price`、`y = mapper.priceToY(price)`（须落在 `[mainChartFrame.minY, mainChartFrame.maxY]` 内，否则不可见返回 `nil`）。
    - `x0 = mapper.indexToX(a0.candleIndex)`、`x1 = mapper.indexToX(a1.candleIndex)`，`minX = min(x0, x1)`、`maxX = max(x0, x1)`。
    - 若 `[minX, maxX]` 与 `[mainChartFrame.minX, mainChartFrame.maxX]` 无交集，返回 `nil`。
    - 输出裁剪后水平段 `(clippedMinX, clippedMaxX)`、高度 `y`、以及各自是否处于 `[mainChartFrame.minX, mainChartFrame.maxX]` 的左/右端点 `startTickX: CGFloat?`、`endTickX: CGFloat?`。
- **与母 spec §5.9 偏差登记（用户拍板 3a-A / 3b-A）**：母 spec 原描述“两端间 K 线根数”；经用户确认采用**含首尾端点**口径 `N = abs(idx2 - idx1) + 1`（同根 `idx1 == idx2` fail-closed，最小有效 `N >= 2`）。
- **端竖标与文字渲染**：
  - 水平测量线：`(clippedMinX, y) -> (clippedMaxX, y)`，按 `DrawingColorResolver.resolve(drawing.colorToken, scheme: scheme)` / `HorizontalLineTool.lineWidth(forThickness: drawing.thickness)` / `HorizontalLineTool.dashPattern(for: drawing.lineStyle)` 绘制。
  - 两端小竖标（数学线段度量样式）：若 `startTickX` / `endTickX` 可见，绘制竖直短线 `(tickX, clamp(y - 8)) -> (tickX, clamp(y + 8))`。
  - 节点圆点：由 `KLineView+Drawing` 现有 `DrawingNodeGeometry` + `DrawingNodeRenderer` 统一接管（无需在 `TimeRulerTool.render` 重复画节点）。
  - 测量文字 `"\(N) 根 ≈ \(M) 天"`（纯布局函数 `TimeRulerMetrics.labelRect(geometry:textSize:mainChartFrame:)` + UIKit 零决策分发绘制）：在可见水平段中点上方（`DrawingLabelLayout` 同款 `gap = 2pt`、防压线、顶边溢出改放下方、水平钳位于 `mainChartFrame`）以 `drawing.colorToken` 与 `DrawingLabelLayout.sanitizedFontSize(drawing.fontSize)` 绘制。
- **`TimeRulerMetrics` 计算口径（host 可测纯函数，3a-A / 3b-A）**：
  - `barCount(anchor0: DrawingAnchor, anchor1: DrawingAnchor) -> Int`：`abs(anchor0.candleIndex - anchor1.candleIndex) + 1`。
  - `estimatedDays(drawing: DrawingObject, period: Period, candles: [KLineCandle]) -> Int?`：
    1. 校验 `drawing.toolType == .timeRuler`、`drawing.anchors.count >= 2`、`a0.candleIndex != a1.candleIndex`。
    2. `n = barCount(anchor0: a0, anchor1: a1)`。
    3. 若 `candles.indices.contains(a0.candleIndex) && candles.indices.contains(a1.candleIndex)`：
       使用 `TrainingSetPeriodSemantics.shanghaiCalendar` 计算两根 K 线 `Date(timeIntervalSince1970: TimeInterval(datetime))` 各自 `startOfDay` 之间的日历天数差：`max(1, abs(dayDiff))`。
    4. 若任一索引越界（例如拖出左/右历史范围外）则按 6 周期固定换算系数（`m3: n/80*1.4`, `m15: n/16*1.4`, `m60: n/4*1.4`, `daily: n*1.4`, `weekly: n*7`, `monthly: n*30`）四舍五入后取 `max(1, Int(raw.rounded()))`。
  - `formattedText(bars: Int, days: Int) -> String`：`"\(bars) 根 ≈ \(days) 天"`。
- **渲染管线与 UIKit 文本分发（`KLineRenderState` → `KLineView` → `KLineView+Drawing`）**：
  - `DrawingTool` 协议签名**保持不变**。
  - `KLineRenderState` 新增 `public let timeRulerDays: [DrawingID: Int]`（默认参数 `= [:]`，兼容现有测试构造）。
  - `RenderStateBuilder.make` 在执行完 `applyNodeDragOverride` **之后**，对所有可见 `.timeRuler` 画线计算 `TimeRulerMetrics.estimatedDays(drawing:period:candles:)` 并写入 `timeRulerDays`，确保拖节点时 `"N 根 ≈ M 天"` 逐帧实时刷新。
  - `KLineView.draw(_:)`（`KLineView.swift:138`）向 `drawDrawings(..., timeRulerDays: renderState.timeRulerDays)` 透传（`timeRulerDays` 设默认参数 `= [:]` 保持现有 `DrawDrawingsDispatchTests` 调用无破坏）。
  - `KLineView+Drawing.drawDrawings(...)` 沿用水平线/黄金率既有“纯函数决策 + UIKit 机械绘制”扩展 `if/else if` 分发链：
    - `.cycle` / `.fib`（`drawing.labelMode == .show`）→ 从 `CycleLineTool.visibleGeometry` / `FibonacciTimeTool.visibleGeometry` 提取可见竖线，调 `DrawingVerticalLabelLayout.layout(...)`（字体 `DrawingLabelLayout.sanitizedFontSize(drawing.fontSize)`，颜色 `drawing.textColorToken`）机械绘制数字。
    - `.timeRuler` → 取 `TimeRulerTool.visibleGeometry` 与 `timeRulerDays[drawing.id]`（若缺省由 `bars` 与 `period` 按固定系数回退，避免纯调用 `drawDrawings` 时文字空白），调 `TimeRulerMetrics.labelRect(...)` 机械绘制 `"\(bars) 根 ≈ \(days) 天"`。
- **`hitTest`**：命中可见水平度量段或左右可见小竖标（容差 `11pt`，满足 `visibleGeometry != nil`）。

---

### D179 · 统一拖动载荷 `NodeDragPayload`、无节点拖线与 `.timeRuler` 水平约束（严守 D32）

1. **`DrawingSession` 扩展（保持 G14 / G15 唯一写入结构）**：
   - 在 `DrawingSession` 保留现有 `NodeDragOwner`，扩展辅助枚举：
     - `public enum NodeDragMode: Sendable, Equatable { case singleAnchor, cycleSpacing, translateAll, timeRulerHorizontal }`
     - `NodeDragOwner` 增加带默认值字段 `public let mode: NodeDragMode`（默认 `.singleAnchor`，现有调用无需改动）。
   - 新增 `public enum NodeDragPayload: Sendable, Equatable { case single(DrawingAnchor); case all([DrawingAnchor]) }`。
   - `DrawingSession` 用 `@ObservationIgnored public private(set) var nodeDragPayload: NodeDragPayload? = nil` 替换存储字段 `nodeDragCurrent`，同时保留只读计算属性：
     `public var nodeDragCurrent: DrawingAnchor?`（`.single(a) -> a`；`.all(arr) -> arr.first`）。
   - 保持**全文件恰好 2 处 `nodeDragOwner =` 赋值**（与 G15 一致，不留兼容重载以免破坏 G15）：
     - `beginNodeDrag(_ owner: NodeDragOwner, payload: NodeDragPayload)`（同步更新 `NodeDragSourceGuardTests` G15 函数签名、payload 赋值检验，以及 §3.2 列出的全部既有调用点）
     - `endNodeDrag()`（同时置 `nodeDragOwner = nil` 与 `nodeDragPayload = nil`，同步更新 G15 end 分支断言）
   - `DrawingEditRouter.swift` 继续禁止出现 `nodeDragPayload` / `nodeDragCurrent` 与拖线写库调用（遵守 G14）。
2. **`DrawingNodeDrag.computePayload`（基于既有连续位移 `anchorDelta`）**：
   - 复用既有连续位移纯函数 `DrawingNodeDrag.anchorDelta(translation: translation, mapper: mapper)`（其 `(translation.x / step).rounded()` 已是连续步距计算，与 `mapper.xToIndex` 无关，无需新增 `CoordinateMapper` 方法）。
   - 保留既有 `DrawingNodeDrag.draggedAnchor(...)` 接口不变，在其之上新增 `computePayload(drawing:originalAnchors:owner:translation:mapper:tool:) -> NodeDragPayload?` 分 4 支：
     - `.singleAnchor`：调用既有 `draggedAnchor(...)`，返回 `.single(anchor)`。
     - `.timeRulerHorizontal`：将 `owner.anchorIndex`（`0` 或 `1`）加上 `delta.index` 并经 `clampIndex` 限幅到视口可见索引，**同时两锚共享目标价位** `let syncedPrice = clampPrice(...)`，返回 `.all([newA0, newA1])`。
     - `.cycleSpacing`：以 `delta.index` 计算 `cand1 = original[1].candleIndex + delta.index` 并钳位于 `[visMinIdx, visMaxIdx]`。若 `cand1 == a0`（与锚 0 重合）：按拖动符号方向 `sign = delta.index >= 0 ? 1 : -1` 优先退让 1 格到 `a0 + sign`；若 `a0` 恰位于 `[visMinIdx, visMaxIdx]` 端点导致 `a0 + sign` 出界，则改退到对侧合法邻居 `a0 - sign`；若极窄视口仅剩单根 (`visMinIdx == visMaxIdx == a0`) 则保留 `original[1].candleIndex`，确保永不产出 `step == 0` 且越过 `a0` 时自动翻转方向（**2c-A**）。`price` 保持原值，返回 `.single(newA1)`。
     - `.translateAll`（`.cycle` 其它竖线 & `.fib` 任一竖线）：全锚 `candleIndex + delta.index`、`price` 不变；若全员滑出视口（`visibleGeometry == nil`），向原拖动反方向单调二分/回退求解使**至少 1 条生成竖线落在 `[mainChartFrame.minX, mainChartFrame.maxX]` 内**的最大合法 `deltaIdx`（允许锚 0 滑出左界外，满足 **5A**）。对 `.fib`（1 锚）返回 `.single(cand[0])`；对 `.cycle`（2 锚）返回 `.all([cand0, cand1])`。
3. **`ChartContainerView` 捕获与提交（严守 G2 / G3① / G6 / G8 / G9 / D32 / 4A）**：
   - **保持现有签名完全不变**：`captureNodeDragCandidate(at point: CGPoint)`（无返回值，写入 `private var nodeDragCandidate: DrawingSession.NodeDragOwner?`），`acceptNodeDragCandidate() -> Bool`，`handleNodeDrag(translation:phase:)`：
     - `captureNodeDragCandidate(at point: CGPoint)`：
       - **先调** `DrawingEditRouter.nodeDragPreconditions(engine: engine, panel: panel, point: point)`（已天然校验选中态/4A `.draw` 态/面板匹配/盾/`!locked`）。
       - **禁止引入 `DrawingHitTester`**（保留 G2 源码守卫），按工具分支：
         - 若 `DrawingNodeGeometry.toolsWithNodes.contains(drawing.toolType)`：调 `DrawingNodeGeometry.hitTestNode(...)`；若 `.timeRuler` → `mode = .timeRulerHorizontal`，否则 `.singleAnchor`。
         - Else 若 `drawing.toolType == .cycle`：调 `CycleLineTool.hitRole(drawing: drawing, point: point, mapper: mapper)`；`.secondLine` → `(anchorIndex: 1, mode: .cycleSpacing)`，`.otherLine` → `(anchorIndex: 0, mode: .translateAll)`。
         - Else 若 `drawing.toolType == .fib`：若 `FibonacciTimeTool().hitTest(point: point, mapper: mapper, drawing: drawing)` → `(anchorIndex: 0, mode: .translateAll)`。
     - `handleNodeDrag` 的 `.began` / `.changed` 调 `DrawingNodeDrag.computePayload(...)` 写入 `session.beginNodeDrag(c, payload: payload)` 与 `session.updateNodeDragPayload(payload)`。
     - `finalizeAndCommit(owner:payload:)`：先 `engine.drawingSession.endNodeDrag()`，再按 `.single(a)` 调 `engine.updateDrawingAnchor(...)`、`.all(anchors)` 调 `engine.updateDrawingAnchors(...)` → **一次完整拖动 = 撤销栈恰好 1 条 `.replaced` 记录**。
     - 未命中任何选中节点或无节点竖线时 → `nodeDragCandidate == nil` → `acceptNodeDragCandidate()` 返 `false`，一字不变落回 D32 单指平移 / 竖甩切周期 / 双指缩放。
4. **`RenderStateBuilder.applyNodeDragOverride`（遵守 G10）**：
   - `.single(a)` 覆盖 `d.anchors[owner.anchorIndex]`；`.all(anchors)` 当数量一致时整体覆盖 `d.anchors`（随后由 `RenderStateBuilder.make` 实时计算 `.timeRuler` 的 `timeRulerDays`）。

---

### D180 · 引擎原子多锚写入 `TrainingEngine.updateDrawingAnchors`

- 文件：`ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingEngine.swift`
- 签名：`@discardableResult func updateDrawingAnchors(id: DrawingID, anchors: [DrawingAnchor]) -> Bool`（`@MainActor` 由 `TrainingEngine` 继承，完全对齐 `TrainingEngine.swift:1291-1325` 的 `updateDrawingAnchor`）。
- 6 道守卫与撤销纪律（逐条镜像 `updateDrawingAnchor`，**禁止**使用 `performDrawingAction`，确保 U-G5 全仓恰好 1 处调用点不变量不被破坏）：
  - `⓪ guard flow.mode != .review else { return false }`
  - `① guard !id.isEmpty` 且 `drawings` 中**唯一**匹配 `id`（`matches.count == 1, let i = matches.first`）
  - `② guard !old.locked else { return false }`
  - `②b guard DrawingStyleAvailability.isEditableToolType(old.toolType) else { return false }`
  - `③ guard !loadedDrawingsLossy.hasKnownFutureEnumValues(liveIds: [id]), !loadedDrawingsLossy.hasKnownFutureFields(liveIds: [id]) else { return false }`
  - `④ guard anchors.count == old.anchors.count else { return false }`（不改变锚点个数）
  - `⑤ guard anchors.allSatisfy({ $0.period == old.period }) else { return false }`（D29 + N8 同周期约束）
  - `⑥ D80 未变短路`：按 `old` 逐字段拷贝仅替换 `anchors` 构造 `updated`（显式传 `period: old.period`、`isExtended: old.isExtended`），执行 `guard updated != old else { return true }`（内容完全相同返回 `true` 且零副作用、不增量 `drawingsRevision`、不写入空撤销，完全对齐 `UpdateDrawingAnchorTests.swift:36-55`）。
  - 落盘：`drawings[i] = updated`、`recordDrawingUndoDelta(.replaced(before: old, after: updated, at: i))`（仅 1 条撤销记录）、`drawingsRevision += 1`、`return true`。
- 同步更新 `DrawingUndoSourceGuardTests`：`TrainingEngine.swift` 结构化写入点预期表追加 `"updateDrawingAnchors": 1`（总数 `12 -> 13`）。

---

### D181 · `DrawingTypeOverlay` 10 工具 6+4 紧凑两行布局

- 文件：`ios/Contracts/Sources/KlineTrainerContracts/UI/DrawingTypeOverlay.swift`
- **布局结构（6A）**：
  - 外层 `VStack(alignment: .leading, spacing: 6)`，`padding(.horizontal, 10)`、`padding(.vertical, 6)`、`.frame(maxWidth: .infinity)`：
    - **Row 1**（`HStack(spacing: 8)`）：`[.horizontal, .trend, .channel, .rect, .polyline, .golden]`
    - **Row 2**（`HStack(spacing: 8)`）：`[.wave, .cycle, .fib, .timeRuler]` + `Spacer(minLength: 0)` + `⇅`（`32×32pt`，`accessibilityLabel = "切换面板位置"`）
  - 单按钮尺寸从 `36×32pt` 微调为 `38×30pt`（两行总高 `30 + 6 + 30 + 12 = 78pt` ≤ `86pt`；Row 1 内容宽 `6×38 + 5×8 = 268pt + 20 = 288pt <= 374pt`，390pt / 430pt iPhone 均单调不溢出）。
  - 通过共享 `@ViewBuilder private func toolButton(_ t: DrawingToolType) -> some View` 统一渲染，严格保留 `DrawingInteractionUISourceGuardTests` 必需的字面量（`let isLit = isDrawMode && activeTool == t`、`.stroke(isLit ? Color.accentColor : Color.secondary.opacity(0.35), lineWidth: 1.5)`、`.foregroundStyle(isLit ? Color.accentColor : Color.secondary)`、零 `activeDrawingTool`）。
- **新增 3 个图标与无障碍名称**（相对 2026-07-03 HTML 参考稿微调：`#ic-period` 原为 3 根，P2b 改为 4 根等距竖线以与 4 根斐波那契节奏直观区分）：
  - `.cycle` → Canvas 4 条等距竖线（`x = 0.16, 0.39, 0.62, 0.85`），标签 `"周期线"`
  - `.fib` → Canvas 4 条递减→递增间距竖线（`x = 0.14, 0.28, 0.50, 0.84`），标签 `"斐波那契"`
  - `.timeRuler` → Canvas 水平尺带两端小竖标（对应 `#ic-timescale`），标签 `"时间尺"`
- **屏蔽与不变量验证**：更新 `DrawingTapHitShieldTests` 原单行断言（`<= 45pt` / 7 按钮）为两行 10 按钮断言（`<= 86pt`、覆盖 374pt/414pt 宽度、展开态下面板拦截罩完整覆蓋两行区域不穿透）；保持 `DrawingLayoutInvariantTests` 四态帧零抖动。

---

### D182 · `.timeRuler` 提交等高归一化与零迁移不变量

- `DrawingSession.commitPending`：对 `.timeRuler` 提交的 `[a0, a1]` 自动归一化为 `[a0, DrawingAnchor(period: a1.period, candleIndex: a1.candleIndex, price: a0.price)]`。
- 零迁移不变量：`DrawingToolType` rawValue 字符串 `"cycle"` / `"fib"` / `"timeRuler"` 已自历史契约稳定存在，JSON / SQLite `LossyDrawingArray` 无损编解码，`CONTRACT_VERSION` 与 `user_version` 均不变。

---

### D183 · 既有 `.cycle` 测试桩与 `beginNodeDrag` / 四集等价重构清单

1. **P2a 遗留 `.cycle` 测试桩迁 `.text`（15 文件）**：以下测试文件将此前借用 `.cycle` 充当“未实现工具”的测试桩统一改用 `.text`（同时为 `.cycle`/`.fib`/`.timeRuler` 补齐正实现断言）；此外 `ModelsTests.swift:44-52,229-241` 与 `DrawingToolManagerTests.swift:117-125` 虽含 `.cycle` 字面但属 `implemented` 无关的原始枚举往返/注入字面校验，经核实不受影响，保留原样：

1. `Drawing/DrawingObjectStyleEditTests.swift`（`:58-70, 99-100, 127-128`；`:73-74` `implemented == toolsWithStyleMatrix` 随双方同步扩至 10 仍成立）
2. `Drawing/DrawingEditDurabilityGateTests.swift`（`:127-128, 265-284`）
3. `Drawing/DrawingNodeGeometryTests.swift`（`:27-32, 127-134`，同时重写 `nodeTableIsSetEquality` 为 `toolsWithNodes` 8 + `toolsWithoutNodes` 2 互斥完备分区）
4. `Drawing/NodeDragPreconditionsTests.swift`（`:117`）
5. `Drawing/DrawingToolTypeCaseIterableTests.swift`（`:27-29`，`implemented` 7 → 10）
6. `Drawing/DrawingToolStyleMatrixTests.swift`（`:12-24, 141-155`，注册表 7 → 10、未实现表外工具 6 → 3、补三工具全矩阵断言）
7. `Drawing/DrawingDefaultStyleSanitizeTests.swift`（`:43-51`）
8. `Drawing/TrendLineEditRouterTests.swift`（`:34-41, 150-151`；**D145 四集等价重构为三集等价 + 节点分区**：`implemented == Set(Registry.keys) == toolsWithStyleMatrix == expected10`，且 `toolsWithNodes (8)` ⊔ `toolsWithoutNodes (2)` = `expected10`）
9. `Drawing/DrawingUndoStackTests.swift`（`:220-222`）
10. `Drawing/DrawingEditRouterTests.swift`（`:343-356`）
11. `Drawing/UpdateDrawingAnchorTests.swift`（`:177-180`）
12. `Drawing/DefaultDrawingInputControllerTests.swift`（`:119, 142`）
13. `Render/ChartContainerViewDrawingSessionTests.swift`（`:81-112`）
14. `Render/KLineViewCompileTests.swift`（`:49`）
15. `TrainingEngineDrawingSessionTests.swift`（`:368, 384, 1165`）

2. **`beginNodeDrag(_ owner:payload:)` 签名升级调用点全表（G15 不容兼容重载）**：
   - 生产（2 处）：`DrawingSession.swift:225`（定义）、`ChartContainerView.swift:581`（消费 `payload:`）
   - 守卫与测试（25 处跨 8 文件）：`NodeDragSourceGuardTests.swift:378,384,385`（G15 begin/end）、`NodeDragEditRouterGateTests.swift`（8 处：`:83,107,129,148,171,194,221,245`）、`DrawingNodeDragSessionTests.swift`（4 处：`:22,32,44,59`）、`GoldenWaveIntegrationTests.swift`（2 处：`:436,457`）、`PolylineNodeDeleteTests.swift`（`:228`）、`NodeDragRenderOverrideTests.swift`（6 处：`:119,150,186,223,266,421`）、`NodeDragCandidateTests.swift`（2 处：`:606,651`）、`TrainingEngineDrawingSessionTests.swift`（`:121`）。

---

## §2 边界约束与并行隔离禁区

| 禁止范围 | 具体条目 |
|---|---|
| 后续分片功能（⛔ 本片不做） | **P3**（`TextTool` 与文字输入）、**P4**（局部放大镜与高低点吸附开关）、**P5**（复盘删除/隐藏画线）、**P6**（主页全局默认画线配置） |
| 版本号禁动 | `Models.CONTRACT_VERSION`（`"1.16"`）、`PRAGMA user_version`（`8`） |
| 其它并行轨道文件禁触（⛔ 严禁修改） | `backend/**`、`docs/runbooks/**`、`docs/governance/**`、`kline_trainer_*`、`DefaultTrainingSetReader.swift`、`DefaultZipExtractor.swift`、`KlineTrainerApp.swift`、`AppConfig.swift` |
| 设计底线 | 禁止 `selectionRGBA` 蓝线（D108）；禁止改写 D32 普通平移/甩动/缩放路径；禁止 `isRenderableSubType` 流入 `UI/` 或 `Render/`（D120） |

---

## §3 源码与既有测试/守卫同步修改清单

### 3.1 生产源码变更清单

| 文件 | 变更要点 |
|---|---|
| `Models/Models.swift` | `DrawingToolType.implemented` 增 `.cycle, .fib, .timeRuler`（共 10 个） |
| `Drawing/DrawingToolRegistry.swift` | 注册 `.cycle`, `.fib`, `.timeRuler`（共 10 个） |
| `Drawing/DrawingStyleAvailability.swift` | `styleRules` 增加 `.cycle`, `.fib`, `.timeRuler` 规则（共 10 键） |
| `Drawing/DrawingNodeGeometry.swift` | `toolsWithNodes`（8 个含 `.timeRuler`）+ 新增 `toolsWithoutNodes`（`.cycle, .fib`）互斥完备分区 |
| `Drawing/CycleLineTool.swift` | 新建：周期线几何（`step == 0` fail-closed、`k >= 0`）、渲染、晕圈+双向句柄、`triggersLoupeOnDrag = true`、`hitRole` / `hitTest` |
| `Drawing/FibonacciTimeTool.swift` | 新建：斐波那契几何（去重数列）、渲染、晕圈、`triggersLoupeOnDrag = false`、`hitTest` |
| `Drawing/TimeRulerTool.swift` | 新建：时间尺几何（`N >= 2` fail-closed）、水平尺 + 两端竖标、`hitTest` |
| `Drawing/TimeRulerMetrics.swift` | 新建：`barCount`（含端点）、`estimatedDays`（Asia/Shanghai 实日差 + 6 周期回退）、`labelRect` 纯函数 |
| `Drawing/DrawingLabelLayout.swift` | 扩展 `DrawingVerticalLabelLayout`：周期线 / 斐波那契底缘右贴标注、防裁切与全局水平去碰撞 |
| `Drawing/DrawingSession.swift` | 新增 `NodeDragMode`、`NodeDragPayload`、`nodeDragPayload`、`updateNodeDragPayload`、只读 `nodeDragCurrent`、`beginNodeDrag(_:payload:)`、`commitPending` 的 `.timeRuler` 等高归一化；保仅 2 处 `nodeDragOwner =` |
| `Drawing/DrawingNodeDrag.swift` | 保留 `draggedAnchor`，新增 `computePayload` 支持 4 模式与 2c-A / 3c-A / 5A 钳位与方向翻转 |
| `TrainingEngine/TrainingEngine.swift` | 新增原子多锚写入 `updateDrawingAnchors(id:anchors:)`（6 道守卫 + D80 未变返 `true` + 单条 `.replaced`） |
| `Render/KLineRenderState.swift` | 新增 `timeRulerDays: [DrawingID: Int] = [:]` |
| `Render/KLineView.swift` | `draw(_:)` 向 `drawDrawings` 透传 `renderState.timeRulerDays` |
| `Render/KLineView+Drawing.swift` | `drawDrawings` 增 `timeRulerDays: [DrawingID: Int] = [:]` 参数，零决策绘制 `.cycle`/`.fib` 底部序号与 `.timeRuler` `"N 根 ≈ M 天"` |
| `Render/RenderStateBuilder.swift` | `applyNodeDragOverride` 支持 `.all` 载荷，在 override 后填充 `.timeRuler` 的 `timeRulerDays` |
| `Render/ChartContainerView.swift` | `captureNodeDragCandidate(at:)` 保原签名分流有节点/无节点捕获（禁 `DrawingHitTester`）；`finalizeAndCommit` 分流调 `updateDrawingAnchors` |
| `UI/DrawingTypeOverlay.swift` | 10 工具 6+4 紧凑两行布局 + 3 个 Vector Canvas 图标 + 无障碍标签 |

### 3.2 既有守卫与测试同步点

- `DrawingUndoSourceGuardTests.swift`：`TrainingEngine.swift` 写入表新增 `"updateDrawingAnchors": 1`（合计 `12 -> 13`）；U-G5 全仓仅 1 处 `performDrawingAction` 保持不动。
- `NodeDragSourceGuardTests.swift`：
  - G10：既有禁止串 `"updateDrawingAnchor"` 作为子串已天然拦截 `"updateDrawingAnchors"`，无需重复列项；
  - G15：`beginNodeDrag` 函数签名与断言同步改为 `_ owner: NodeDragOwner, payload: NodeDragPayload` / `nodeDragPayload = payload`，`endNodeDrag` 同步改为 `nodeDragPayload = nil`，保持全文件 `nodeDragOwner =` 恰好 2 处；
  - G2 / G3① / G6 / G8 / G9 / G14 全部切片锚点保持完全不动。
- `DrawingNodeGeometryTests.swift`：更新 `nodeTableIsSetEquality` 检验 `toolsWithNodes`（8）与 `toolsWithoutNodes`（2）互斥且并集等于 `implemented`（10），`.cycle` 桩迁 `.text`。
- `TrendLineEditRouterTests.swift`：`:34-41` D145 四集等价重构为「三集等价（`implemented == Registry == toolsWithStyleMatrix == 10`）+ `toolsWithNodes (8)` ⊔ `toolsWithoutNodes (2)`」。
- `DrawingToolStyleMatrixTests.swift`：表键 7→10，表外 6→3，新增三工具全 36 格矩阵断言。
- `DrawingTapHitShieldTests.swift`：原 P2a 单行 `<= 45pt`（7 图标）更新为 10 工具两行 `<= 86pt`（374pt/414pt），屏蔽罩覆蓋两行面板；补 `DrawingTypeOverlay(.cycle/.fib/.timeRuler)` + `DrawingStyleParams` 实例化及面板禁/启用状态断言（对齐 Catalyst 先例）；另 `DrawingInteractionUISourceGuardTests`、`DrawingLayoutInvariantTests` 全绿。
- 上述 D183 所列 15 个 `.cycle` 桩文件及 8 个 `beginNodeDrag` 调用测试文件同步更新。

---

## §4 必测矩阵与验证门禁

### 4.1 单元测试矩阵（TDD 逐项补齐）

1. **三工具核心几何 / 渲染 / 命中**：
   - `CycleLineToolTests`：`step > 0` 向右/`step < 0` 向左等距序列；`step == 0` fail-closed；锚 0 出左界但后续周期线仍入框；序号 `0,1,2...`；`hitRole` 对第 2 根与其它根区分及最近线仲裁；选中光晕不染蓝；`hitTest` 边界。
   - `FibonacciTimeToolTests`：去重序列 `0,1,2,3,5,8,13,21,34...`；动态至主图右缘；`triggersLoupeOnDrag == false`；选中光晕不染蓝；只右向延展不向左；`hitTest` 边界。
   - `TimeRulerToolTests` & `TimeRulerMetricsTests`：`N = abs(idx2 - idx1) + 1`；同根 `N < 2` fail-closed；上海时区实日历天数（含日内保底 `1`、跨周末、跨月末/跨年）；越界索引 6 周期换算全覆蓋（`m3/m15/m60/daily/weekly/monthly`）；水平等高与两端竖标渲染及 `hitTest`。
   - `DrawingVerticalLabelLayoutTests`：底缘不超界、右缘防裁切（左翻/不出界）、过密水平碰撞剔除、`.hidden` 不出标。
2. **交互、拖线、撤销与手势**：
   - 拖 `.cycle` 第 2 根改步长（含跨过 `a0` 方向翻转 + 落 `a0` 钳位不消失）；拖 `.cycle` 其它根整体平移（允许锚 0 出左界，末尾仍至少 1 线入框；**单次拖动 = 撤销栈恰好 1 条 `.replaced`**）；Undo/Redo 还原双锚。
   - 拖 `.fib` 任一竖线整体平移 + 单条 Undo/Redo。
   - 拖 `.timeRuler` 端节点（水平更新单端索引 + 同步双端 `price` + `"N 根 ≈ M 天"` 实时更新 + 单条 `.replaced` Undo/Redo）。
   - 锁定时（`isLocked == true`）`.cycle`/`.fib`/`.timeRuler` 均拖不动；`.draw` 态无 pending 自动选中时直拖可编辑（4A）；空白处拖拽严格走 D32 平移/切周期/缩放不退化。
3. **三组端到端硬举证**：
   - **举证 1（零迁移往返）**：`.cycle`/`.fib`/`.timeRuler` 经 JSON `LossyDrawingArray` 与 SQLite 读写往返无损，`CONTRACT_VERSION == "1.16"`、`user_version == 8`。
   - **举证 2（同周期不变量）**：必须使用 `TrainingEngineInteractionTests.engineMultiPeriod()` + `.toSmaller`（验证三工具挂 `.m60` 切到 `.m15/.m60` 时按所在面板周期保留/不可见，且切周期同步作废进行中的 `nodeDragOwner`/`nodeDragPayload`）。
   - **举证 3（三路径持久化）**：覆盖 `finalize`（完结落库编码）、`pending`（`PendingReplay` 挂起编码往返与重建）、`review`（`appendReviewDrawing` / `reviewDrawings` / `loadedReviewLossy.reconciled`）三条持久化路径。
4. **UI 控件 Catalyst 先例检查（对齐 `DrawingTapHitShieldTests`）**：
   - `DrawingTypeOverlay` 在 `.cycle`/`.fib`/`.timeRuler` 点亮态与 6+4 两行 `<= 86pt` 屏蔽覆盖；`DrawingStyleParams` 为 3 新工具实例化后的禁用状态验证（无线型，`.timeRuler` 无标注，`.cycle`/`.fib` 仅 `隐藏/显示`）。

### 4.2 三项强验证门禁（实施完成后全部跑通）

1. **Host `swift test`**：`cd ios/Contracts && swift test` 全绿。
2. **Mac Catalyst Build & Test + Gate**：`xcodebuild` Mac Catalyst `build-for-testing` / `test-without-building` + `.github/scripts/catalyst-gate.sh` + `.github/scripts/catalyst-gate.test.sh`（同步基线后全绿）。
3. **iOS App `build-for-running`**：真实 iOS 目标编译全绿。

---

## §5 独立评审记录（Review Routing V1.7.1）

```markdown
Review Tier: L2 Spec Review (W3)
Candidate: go_glm53 (opencode-go/glm-5.3, thinking=high)
Harness: omp/19.1.1 (--no-tools --tools read,grep,glob --no-lsp --mode json --print --no-session --config /tmp/omp-p2b-overlay.yaml)
Scope: docs/superpowers/specs/2026-12-03-drawing-tools-P2b-cycle-fib-timeruler-design.md (against branch drawing/p2b-cycle-fib-timeruler @ 94a36e9c)
Rounds: 2 / soft_limit=3 (hard_limit=6)

### Round 1 — CHANGES_REQUIRED
- Runtime Observed: provider=opencode-go, model=glm-5.3, exit=0, errors=[], events=12785, tool_calls=210 (read/grep/glob)
- Blocking (1):
  - B1 (D180): `updateDrawingAnchors` 原描述引用不存在的 `isDrawInteractionActive` / `recordUndoEntry(.drawingsChanged(...))` / `performDrawingAction` 包裹与反转 D80 短路，会破坏 U-G5 仅 1 处 `performDrawingAction` 不变量。→ 已改写为逐条镜像 `TrainingEngine.swift:1291-1325`（6 道守卫 + D80 未变返 `true` + 1 次 `recordDrawingUndoDelta(.replaced)` + 禁 `performDrawingAction`）。
- Major (4):
  - M1: 修正虚假签名与成员名（`nodeDragPreconditions(engine:panel:point:)`、`captureNodeDragCandidate(at:)` 返 Void、`HorizontalLineTool.lineWidth/dashPattern` + `DrawingColorResolver.resolve`、`DrawingNodeDrag.anchorDelta`、真实 3 持久化路径）。
  - M2: 补全 `KLineView.draw(_:)` -> `KLineView+Drawing.drawDrawings(..., timeRulerDays:)` -> `DrawingVerticalLabelLayout` / `TimeRulerMetrics.labelRect` UIKit 零决策文本分发链，并把 `KLineView.swift` / `KLineView+Drawing.swift` 纳入 §3.1。
  - M3: 补全 `beginNodeDrag(_:payload:)` 签名升级涉及的 2 处生产 + 25 处守卫/测试调用点清单。
  - M4: 明确 `TrendLineEditRouterTests.swift:34-41` 由 D145 四集等价重构为三集等价 + `toolsWithNodes (8)` ⊔ `toolsWithoutNodes (2)`。
- Minor: 补齐 G10/G15 精确断言、`CycleLineTool.triggersLoupeOnDrag = true`、母 spec §5.7/§5.9 偏差显式登记、全局标签碰撞检查、`.cycleSpacing` 视口边界兜底、`secondLineX == nil` 说明、`ModelsTests`/`DrawingToolManagerTests` 豁免说明及 Catalyst 3 工具实例化测试要求。

### Round 2 (Corrective Review, Same Reviewer) — PASS
- Runtime Observed: provider=opencode-go, model=glm-5.3, exit=0, errors=[], events=4809, tool_calls=74 (read/grep/glob)
- Blocking: None
- Major: None
- Verdict: PASS（所有 R1 Blocking/Major/Minor 均对照仓库源码实证核实清零，未引入新矛盾。）
```
