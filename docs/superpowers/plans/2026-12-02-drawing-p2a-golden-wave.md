# P2a：黄金率 `GoldenRatioTool` + 波浪尺 `WaveRulerTool` + 两列对齐比例股价标注 + 样式投影泛化 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 在独立分支 `drawing/p2a-golden-wave`（基线 `62d4cb7f` P1c-6 #221）上交付 P2a：泛化 `DrawingDefaultStyle.projected(for:)` 支持非 `.straight` 工具默认回落 `.segment`，实现 `GoldenRatioTool`（2 锚）与 `WaveRulerTool`（3 锚）、共用两列对齐「比例 + 股价」纯排版 `DrawingRatioLabelLayout`，扩展四处登记与 `DrawingTypeOverlay` 紧凑单行 7 图标，同步全部 19 项既有测试与源码守卫并通过三项 iOS 验证门。

**Architecture:** 跨平台 CoreGraphics 层新增 `GoldenRatioTool`、`WaveRulerTool`（各由单一 `nonisolated static visibleGeometry` 驱动 `render` / `hitTest` / `isVisible` / 标注数据）与 `DrawingRatioLabelLayout`（`batch` + `layout` 纯函数完成四象限两列对齐与优先级碰撞抽稀）；`DrawingStyleAvailability` 新增 `defaultRenderableSubType` 供 `DrawingDefaultStyle.projected(for:)` 按工具回落；UIKit/SwiftUI 侧仅在 `KLineView+Drawing` 薄分发绘制双列文本并在 `DrawingTypeOverlay` 采用紧凑单行（`36×32pt`, `spacing: 6`, `326pt` 总宽）。

**Tech Stack:** Swift 6 (`swift-testing` / XCTest)、CoreGraphics、SwiftUI/UIKit（`#if canImport(UIKit)` + Mac Catalyst 门）、SQLite/GRDB (`KlineTrainerPersistence`)。

**Spec:** [`docs/superpowers/specs/2026-12-02-drawing-tools-P2a-golden-wave-design.md`](../specs/2026-12-02-drawing-tools-P2a-golden-wave-design.md)（决策 D167–D173；已通过 L2 Spec Review）

**Plan Review 记录（`review-routing` V1.7.1）：**

```text
Review: Plan Review / docs/superpowers/plans/2026-12-02-drawing-p2a-golden-wave.md
Tier: L2
Reviewer requested: omp / opencode-go / glm-5.3 / high (repository_read_only, tools: read,grep,glob)
Runtime observed: exit=0, provider=opencode-go, model=glm-5.3, stopReason=stop, effort=not independently observable, tools_used=[glob, grep, read], errors=none
Reason: W3 必需 Plan Review 门；涵盖 7 个顺序 TDD Task、D167–D173 覆盖、19 项既有测试/守卫同步、跨 Task 接口一致性与三项 iOS 验证门
Outcome: PASS（0 Critical/Major；5 条非阻塞 Minor + 2 条 Suggestion 已在交付前顺手合入 Task 1/2/4/5/6 说明）
Rounds: 1 / 3 / 6
Failed invocations: 0
Fallback / escalation: none
Budget extensions: none
Unresolved blockers: none
```

---

## Global Constraints

- **并行隔离禁区（严禁触碰）**：`backend/**`、`docs/runbooks/**`、`docs/governance/**`、`kline_trainer_*`、`DefaultTrainingSetReader.swift`、`PreviewTrainingSetReader.swift`、`DefaultZipExtractor.swift`、`DownloadAcceptanceRunner.swift`、`TrainingSessionCoordinator.swift`（训练组版本/读取相关代码）、以及 `Models.swift` 中的 `CONTRACT_VERSION`。
- **契约与迁移不变**：`CONTRACT_VERSION` 维持 `"1.15"`，`PRAGMA user_version` 维持 `8`，零 DB 迁移；不改动 `m01-schema-versioning-contract.md`。
- **明确不做**：不做 P2b（`cycle`、`fib`、`timeRuler`、无节点拖线、横向 K 线中心吸附）、不做 P3–P6。
- **用户拍板决议（1A–6A，不可偏离）**：
  - **1A**：`projected(for:)` 对 `.golden`/`.wave` 默认回落 **`.segment`**，绝不改写规范 `defaultStyle.lineSubType`（保持 D149/Q18 跨工具无损往返）。
  - **2A**：`.golden`/`.wave` 在 `.ray` 与 `.segment` 下 `隐藏 / 左 / 右` 均可选（仅 `显示` 灰），`.ray + .left` 靠射线左端起点 `minX + 4pt` 贴线上方两列左对齐并夹入 `mainChartFrame`。
  - **3A**：黄金率 `.ray` 左端起点取 `min(x1, x2)` 至 `frame.maxX`；零价差（`p1.price == p2.price`）及 `.segment` 下 `x1 == x2` fail-closed 不可见；`.ray` 下 `x1 == x2` 且 `< frame.maxX` 允许可见。
  - **4aA / 4bA / 4c**：波浪尺 `.segment` 鱼骨半宽固定 `16pt`（全宽 `32pt`）；`p1-p2` 与 `p2-p3` 连接线参与 `hitTest`（8pt 容差）；连接线与第 0 根横线恒定使用 `[6, 3]` 虚线（`.dash1`），颜色/粗细随 `drawing.colorToken`/`thickness`；第一浪 `p1.price == p2.price` fail-closed 不可见。
  - **5A**：极近比例线按关键档优先级碰撞抽稀隐藏（绝不挪离横线）；比例 `"%.3f"`、股价 `"%.2f"`、`monospacedDigitSystemFont`、字号 `max(9, sanitizedFontSize(fontSize) - 4)`。
  - **6A**：`DrawingTypeOverlay` 紧凑单行（钮 `36×32pt`、`spacing: 6`、左右 `padding: 10`，7 钮 + `⇅` 总宽 `326pt`，在 375/390/430pt 单行不溢出、面板高度零增长）。
- **关键编码不变量**：
  - `GoldenRatioTool` / `WaveRulerTool` `render` 忽略 `isSelected`（D108 绝不变蓝），`render` / `hitTest` / `isVisible` / 标注布局严格共用各自 `nonisolated static visibleGeometry`（D131）；
  - 四集等价不变量：`DrawingToolType.implemented == Set(DrawingToolRegistry.tools.keys) == DrawingStyleAvailability.toolsWithStyleMatrix == DrawingNodeGeometry.toolsWithNodes == [.horizontal, .trend, .channel, .rect, .polyline, .golden, .wave]`；
  - `DrawingToolStyleMatrixGuardTests` 的 `styleRules[` 查表计数须同步由 `5` 更新为 `6`，且 `t2b_validityPredicateNotUsedByUI` 四文件精确集合不变；
  - Catalyst 基线同步：新增 UIKit-gated 测试或总用例数变化超 `±30` 时，必须使用 `python3 .github/scripts/uikit-expected-tests.py` 更新 `.github/scripts/catalyst-uikit-baseline.txt` 并同步 `catalyst-total-baseline.txt`、`fixtures/pass-main-current.log`、`fixtures/all-passed.tests.json` 与 `catalyst-gate.test.sh`。

## Review Focus

1. **波浪尺 `p1`/`p2` 跨价位拖动翻转、同价退化夹回，以及 `.ray` 下 `p3.x >= frame.maxX` 仅连接线可见/命中同源**：拖节点时跨价位实时掉头、零幅第一浪被 `DrawingNodeDrag.draggedAnchor` 夹回不产退化线；`p3.x >= frame.maxX` 时 `lines.isEmpty && spineSegment == nil`，若连接线穿过主图则 `isVisible == true` 且仅命中连接线（Task 2 `WaveRulerToolTests` 与 Task 5 `GoldenWaveIntegrationTests` 覆盖）。
2. **`projected(for:)` 跨工具无损往返（D149/Q18 双半）与越域 `thickness` 透传**：`defaultStyle` 在 `.horizontal(.straight + .left)` ↔ `.golden(.segment + .left)` ↔ `.horizontal` 往返无损；`projected(for:)` 保持不夹取 `thickness` 使 `withStyle` D59 值域闸持续拦截直接调用方越域写入（Task 4 `DrawingDefaultStyleSanitizeTests` & `DrawingObjectStyleEditTests` 覆盖）。
3. **两列标注 `.segment` 极边缘夹取 + 极近比例线优先级抽稀 + 非法测量/损坏字号容错**：验证 `rowH = max(rSize.height, pSize.height)`、`.segment` X/Y 极边缘夹取与 `.ray` 严格上下不压线、`0/1.0/0.5` 优先于 `0.191` 保留且不跨行推开、负数/超大 `fontSize` 夹取及 `blockWidth > frame.width` fail-closed（Task 3 `DrawingRatioLabelLayoutTests` 覆盖）。
4. **波浪尺恒定 `[6, 3]` 虚线与用户 `lineStyle` 像素级正交隔离**：真实 `CGContext` bitmap 下，`lineStyle = .solid` 时 `p1-p2`/`p2-p3` 与第 0 根横线实像素占比落在 `55%...75%`（`[6, 3]` 虚线）而其余 8 档与竖线为 `100%` 连续实线；对照组 `lineStyle = .dash2` 下第 0 根保持 `55%...75%` 而第 1.0 档跌至 `< 50%`（Task 6 `DrawDrawingsDispatchTests` 覆盖）。
5. **7 工具紧凑单行 `DrawingTypeOverlay` 在 375/390/430pt 真实渲染不溢出且四态容器 `frame` 不变**：通过 `ImageRenderer` 测量 7 工具 `DrawingTypeOverlay` 整体宽 `346pt ≤ 374pt`（`390pt` 减容器 `16pt` 外边距；等价内行 `326pt ≤ 354pt`）及四态 `ChartPanelsContainer` 等高不变量与屏蔽罩完整覆盖（Task 6 `DrawingTapHitShieldTests` & 既有 `DrawingLayoutInvariantTests` 覆盖）。

---

### Task 1：`GoldenRatioTool` 纯几何、渲染、命中与可见性（D168）

**Files:**
- Create: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/GoldenRatioTool.swift`
- Create: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/GoldenRatioToolTests.swift`

**Interfaces:**
- Consumes: `DrawingTool`, `DrawingAnchor`, `DrawingObject`, `CoordinateMapper`, `TrendLineTool.distanceFromPoint(_:toSegmentStart:end:)`, `HorizontalLineTool.lineWidth(forThickness:)`, `HorizontalLineTool.dashPattern(for:)`, `DrawingColorResolver.resolve(_:scheme:)`.
- Produces:
  - `@MainActor public struct GoldenRatioTool: DrawingTool`（`type == .golden`, `requiredAnchors == 2...2`）
  - `nonisolated public static let ratios: [(ratio: Double, priority: Int)]`
  - `GoldenRatioTool.LevelLine: Equatable, Sendable`（嵌套结构体：`ratio`, `price`, `priority`, `y`, `start`, `end`）
  - `GoldenRatioTool.VisibleGeometry: Equatable, Sendable`（嵌套结构体：`minX`, `maxX`, `lines: [LevelLine]`）
  - `nonisolated public static func visibleGeometry(for drawing: DrawingObject, mapper: CoordinateMapper) -> VisibleGeometry?`

- [ ] **Step 1: 编写失败单测 `GoldenRatioToolTests.swift`**

覆盖并明确断言 Spec §4.1 要求与 D3 硬约束：
- `requiredAnchors == 2...2` 且 `GoldenRatioTool.type == .golden`。
- 双向 D3 基准：`a0.price = 100, a1.price = 200`（上行）与 `a0.price = 200, a1.price = 100`（下行）均以 `a0` 为 `0.0`、`a1` 为 `1.0`，精确验证 7 档比例 `[0.0, 0.191, 0.382, 0.5, 0.618, 0.809, 1.0]` 价格（误差 `< 1e-9`）且优先级映射无重复 `[0, 5, 4, 2, 3, 6, 1]`。
- `.segment` 水平区间仅跨 `min(x1, x2)...max(x1, x2)` 并裁剪至 `mainChartFrame`（同时测 `a1.candleIndex < a0.candleIndex` 反向落锚）。
- `.ray` 水平区间左端起点取 `min(x1, x2)`（测 `a1.candleIndex < a0.candleIndex` 时起点必为 `x2` 而非 `x1`），右端延至 `frame.maxX`；左出界 clamp 至 `frame.minX`；同 x 且 `< frame.maxX` 保持可见；左端 `>= frame.maxX` fail-closed 返回 `nil`。
- 退化 fail-closed：`anchors.count < 2`、`lineSubType == .straight`、`a0.price == a1.price`、`.segment` 下 `x1 == x2`、溢出 `Int.min` candleIndex、`NaN` price、空 `mainChartFrame`、全部 7 档价格均超出可见 `priceRange` 时 `visibleGeometry == nil`、`isVisible == false`、`hitTest == false`。
- `hitTest`：命中第 0 / 3 / 6 档水平线（含 `±8pt` 容差内）返回 `true`，横线间空隙（距最近线 `> 8pt`）及线段左右端外延返回 `false`。
- `render`（host `CGContext` bitmap）：红色黄金率在 `isSelected: false` 与 `isSelected: true` 下均画出红色水平像素，绝不变蓝（D108）；夜间模式下 `.black` token 绘出纯白像素。

- [ ] **Step 2: 运行定向 `swift test` 验证红灯**

Run: `TMPDIR=/tmp CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache swift test --disable-sandbox --package-path ios/Contracts --filter "GoldenRatioToolTests"`
Expected: FAIL（`GoldenRatioTool` 尚未定义）。

- [ ] **Step 3: 实现 `GoldenRatioTool.swift`**

按 Spec D168 在 `GoldenRatioTool.swift`（仅 `import CoreGraphics`）实现 `GoldenRatioTool`、`LevelLine`、`VisibleGeometry`、`nonisolated public static func visibleGeometry(for:mapper:)`、`render`（统一使用 `drawing.colorToken`、`thickness`、`lineStyle`，`ctx.clip(to: frame)`，忽略 `isSelected`）、`hitTest` 与 `isVisible`。

- [ ] **Step 4: 运行定向 `swift test` 验证转绿**

Run: `TMPDIR=/tmp CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache swift test --disable-sandbox --package-path ios/Contracts --filter "GoldenRatioToolTests"`
Expected: PASS（0 failures）。

- [ ] **Step 5: 提交 Task 1**

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/Drawing/GoldenRatioTool.swift \
  ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/GoldenRatioToolTests.swift
git commit -m "feat(drawing): add GoldenRatioTool geometry, render, hitTest and visibility"
```

---

### Task 2：`WaveRulerTool` 纯几何、鱼骨/射线双形态、恒定虚线、连接线命中与 D106 中间态（D169）

**Files:**
- Create: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/WaveRulerTool.swift`
- Create: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/WaveRulerToolTests.swift`

**Interfaces:**
- Consumes: `DrawingTool`, `DrawingPendingGeometry`, `TrendLineTool.clipSegmentPoints(p1:p2:subType:frame:)`, `TrendLineTool.distanceFromPoint(_:toSegmentStart:end:)`, `HorizontalLineTool.lineWidth(forThickness:)`, `HorizontalLineTool.dashPattern(for:)`, `DrawingColorResolver.resolve(_:scheme:)`, `CoordinateMapper`.
- Produces:
  - `@MainActor public struct WaveRulerTool: DrawingTool`（`type == .wave`, `requiredAnchors == 3...3`）
  - `nonisolated public static let fishboneHalfWidth: CGFloat = 16`
  - `nonisolated public static var constantDashPattern: [CGFloat]`
  - `nonisolated public static let ratios: [(ratio: Double, priority: Int)]`
  - `WaveRulerTool.Segment: Equatable, Sendable`（嵌套结构体：`start`, `end`）
  - `WaveRulerTool.LevelLine: Equatable, Sendable`（嵌套结构体：`ratio`, `price`, `priority`, `isConstantDashed`, `y`, `start`, `end`）
  - `WaveRulerTool.VisibleGeometry: Equatable, Sendable`（嵌套结构体：`connectorSegments: [Segment]`, `spineSegment: Segment?`, `lines: [LevelLine]`）
  - `nonisolated public static func visibleGeometry(for drawing: DrawingObject, mapper: CoordinateMapper) -> VisibleGeometry?`

- [ ] **Step 1: 编写失败单测 `WaveRulerToolTests.swift`**

覆盖 Spec D169、§4.1 与 Review Focus #1：
- `requiredAnchors == 3...3` 且 `WaveRulerTool.type == .wave`。
- 第一浪向上（`a0.price = 100, a1.price = 120, a2.price = 110` → 9 档 `[110, 117.64, 120, 122.36, 130, 137.64, 140, 142.36, 150]`）与向下（`a0.price = 150, a1.price = 130, a2.price = 140` → 9 档 `[140, 132.36, 130, 127.64, 120, 112.36, 110, 107.64, 100]`）双向验证，第三锚 `a2` 恒为 `0.0` 基准。
- `.segment` 模式：`spineSegment != nil`（自 `p3` 处 `y(0.0)` 至 `y(2.0)`），9 档鱼骨短横线均以 `p3.x` 为中心左右对称 `[p3.x - 16, p3.x + 16]`（靠左/右边框时正确裁剪）。
- `.ray` 模式：`spineSegment == nil`，9 档横线自 `max(frame.minX, p3.x)` 延至 `frame.maxX`；当 `p3.x >= frame.maxX` 时 `lines.isEmpty && spineSegment == nil`，若 `p1-p2`/`p2-p3` 仍穿过主图则 `isVisible == true` 且仅命中连接线，若全出框则 `visibleGeometry == nil`（同源不变量）。
- 恒定虚线标识：`connectorSegments` 恒按 `constantDashPattern`（`[6, 3]`）绘制，`lines` 仅 `ratio == 0.0` 的 `isConstantDashed == true`，其余 8 档均为 `false`；验证 `render` 在 `lineStyle == .solid` 下第 0 根横线与连接线含透明虚线间隙、其余 8 档与竖线为连续实线像素，且 `isSelected: true` 绝不变蓝（D108）。
- `hitTest`：命中任一比例位横线、`.segment` 竖线、`p1-p2` 连接线、`p2-p3` 连接线均返回 `true`；`.ray` 模式下原竖线位置（非比例线交叉处）返回 `false`。
- 退化 fail-closed：`anchors.count < 3`、`lineSubType == .straight`、第一浪同价 `a0.price == a1.price`、溢出 `Int.min` candleIndex、`NaN` price 均返回 `nil` / `false`。
- D106 画制中间态（复用 `DrawingPendingGeometry.elements`）：1 锚波浪尺 `marks.count == 1, segments.count == 0`；2 锚波浪尺 `marks.count == 2, segments.count == 1`（`p1-p2` 连线不成尺）。

- [ ] **Step 2: 运行定向 `swift test` 验证红灯**

Run: `TMPDIR=/tmp CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache swift test --disable-sandbox --package-path ios/Contracts --filter "WaveRulerToolTests"`
Expected: FAIL（`WaveRulerTool` 尚未定义）。

- [ ] **Step 3: 实现 `WaveRulerTool.swift`**

按 Spec D169 在 `WaveRulerTool.swift`（仅 `import CoreGraphics`）实现嵌套类型 `Segment`、`LevelLine`、`VisibleGeometry` 与 `WaveRulerTool`（含 `nonisolated public static func visibleGeometry(for:mapper:)`、`render`、`hitTest`、`isVisible`）。注：Spec D169 正文以元组 `(start: CGPoint, end: CGPoint)` 示意，Swift 无法对含元组字段的结构体自动合成 `Equatable`，此处按计划接口嵌套 `WaveRulerTool.Segment: Equatable, Sendable` 落地等价几何。绘制时严格分两遍：先用 `Self.constantDashPattern` 描边 `connectorSegments` 与 `isConstantDashed` 横线，再用 `HorizontalLineTool.dashPattern(for: drawing.lineStyle)` 描边 `spineSegment`（若有）与其余 8 档横线。

- [ ] **Step 4: 运行定向 `swift test` 验证转绿**

Run: `TMPDIR=/tmp CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache swift test --disable-sandbox --package-path ios/Contracts --filter "WaveRulerToolTests"`
Expected: PASS（0 failures）。

- [ ] **Step 5: 提交 Task 2**

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/Drawing/WaveRulerTool.swift \
  ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/WaveRulerToolTests.swift
git commit -m "feat(drawing): add WaveRulerTool geometry, fishbone/ray render, constant dashes and hitTest"
```

---

### Task 3：`DrawingRatioLabelLayout` 共用两列对齐「比例 + 股价」纯函数与碰撞抽稀（D170 前半）

**Files:**
- Create: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingRatioLabelLayout.swift`
- Create: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingRatioLabelLayoutTests.swift`

**Interfaces:**
- Consumes: `GoldenRatioTool.visibleGeometry(for:mapper:)`, `WaveRulerTool.visibleGeometry(for:mapper:)`, `DrawingLabelLayout.sanitizedFontSize(_:)`, `LabelMode`, `LineSubType`.
- Produces:
  - `public struct RatioLabelItem: Equatable, Sendable`（`ratio`, `price`, `lineY`, `lineMinX`, `lineMaxX`, `priority`）
  - `public struct RatioLabelRowPlacement: Equatable, Sendable`（`ratioText`, `priceText`, `ratioOrigin`, `priceOrigin`, `rowBounds`）
  - `public struct RatioLabelBatch: Equatable, Sendable`（`mode`, `subType`, `items`）
  - `public enum DrawingRatioLabelLayout`:
    - `nonisolated public static func ratioFontSize(from rawFontSize: Int) -> CGFloat`
    - `nonisolated public static func formatRatio(_ ratio: Double) -> String`
    - `nonisolated public static func formatPrice(_ price: Double) -> String`
    - `nonisolated public static func batch(for drawing: DrawingObject, mapper: CoordinateMapper) -> RatioLabelBatch?`
    - `nonisolated public static func layout(items: [RatioLabelItem], mode: LabelMode, subType: LineSubType, mainChartFrame: CGRect, measure: (String) -> CGSize) -> [RatioLabelRowPlacement]`

- [ ] **Step 1: 编写失败单测 `DrawingRatioLabelLayoutTests.swift`**

覆盖 Spec D170、§4.1 与 Review Focus #3（使用确定性字体测量闭包，如按字符数 `CGSize(width: CGFloat(s.count) * 6, height: 12)` 验证位数不等时的对齐）：
- 格式与字号：`ratioFontSize` 对 `14 → 10`、`8 → 9`、`-5 → 9`、`48 → 44`、`1_000_000 → 44`；`formatRatio(0.5) == "0.500"`、`formatPrice(9.5) == "9.50"`。
- `batch(for:mapper:)`：`.golden`/`.wave` 在 `.left`/`.right` + `.segment`/`.ray` 返回正确条数与优先级；在 `.hidden`/`.show`/`.straight`/非 `.golden`/`.wave` 工具（如 `.horizontal`）返回 `nil`。
- 两列对齐与镜像（测试混合位数价格 `9.50` 与 `1750.00`）：
  - `.segment + .right`：`ratioOrigin.x < priceOrigin.x`（比例在左贴线、股价在外侧），所有行 `ratioOrigin.x + measure(ratioText).width` 相等且 `priceOrigin.x + measure(priceText).width` 相等（列内右对齐），`rowBounds` 垂直居中于 `lineY`（且验证 `y` 极边缘 clamp 偏移 `≤ rowH / 2`、X 极边缘 clamp `rowBounds.maxX <= frame.maxX`）。
  - `.segment + .left`：`priceOrigin.x < ratioOrigin.x`（股价在外侧左、比例在内侧右贴线），两列列内右对齐且 `rowBounds.minX >= frame.minX`。
  - `.ray + .right`：两列右对齐贴主图右缘（`rowBounds.maxX == frame.maxX - 4`），4 位贵股价格不溢出右缘，贴线上方 `rowBounds.maxY == lineY - 2`；线贴顶边时 fallback 到线下方 `lineY + 2`；上下都不下时 fail-closed 跳过该行（绝不压线）。
  - `.ray + .left`：锚在 `lineMinX + 4`（超右缘时 clamp 至 `frame.maxX - blockWidth`），`ratioOrigin.x < priceOrigin.x`，贴线上方防压线。
- 极近比例线优先级抽稀：黄金率 7 档压缩在 `24pt` 纵高内，验证 `0.000` / `1.000` / `0.500` 保留而中间次级 `0.191` 被隐藏；所有保留行纵向两两间距 `>= 1pt`，且保留行的 `y` 位置不因其他行被推离各自对应横线。
- 非法/超限 fail-closed：`blockWidth > mainChartFrame.width` 返回 `[]`；`NaN` / 负尺寸测量或 `rowH > frame.height` 跳过而不崩溃；`.hidden`/`.show`/`.straight` 返回 `[]`。

- [ ] **Step 2: 运行定向 `swift test` 验证红灯**

Run: `TMPDIR=/tmp CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache swift test --disable-sandbox --package-path ios/Contracts --filter "DrawingRatioLabelLayoutTests"`
Expected: FAIL（`DrawingRatioLabelLayout` 尚未定义）。

- [ ] **Step 3: 实现 `DrawingRatioLabelLayout.swift`**

按 Spec D170 实现全部 `nonisolated public static` 方法与数据结构，确保 `rowH = max(rSize.height, pSize.height)` 每行独立校验、`rowBounds` 居中/贴边计算精确、`measure` 返回非有限或负尺寸时 fail-closed 跳过、防重叠按 `(priority ASC, lineY ASC)` 决策后按 `lineY ASC` 输出。

- [ ] **Step 4: 运行定向 `swift test` 验证转绿**

Run: `TMPDIR=/tmp CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache swift test --disable-sandbox --package-path ios/Contracts --filter "DrawingRatioLabelLayoutTests"`
Expected: PASS（0 failures）。

- [ ] **Step 5: 提交 Task 3**

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingRatioLabelLayout.swift \
  ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingRatioLabelLayoutTests.swift
git commit -m "feat(drawing): add shared two-column DrawingRatioLabelLayout with priority culling"
```

---

### Task 4：`DrawingStyleAvailability` 泛化、`projected(for:)` 回落、四处登记扩为 7 工具与 17 项既有测试/守卫同步（D167 + D171 前半）

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingStyleAvailability.swift:18-105`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Models/DrawingEnums.swift:60-68`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingToolRegistry.swift:10-16`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Models/Models.swift:44-47`（⚠️ 仅改 `implemented`，绝不改 `CONTRACT_VERSION`）
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingNodeGeometry.swift:29-34`
- Modify: Spec §3 行 #1–#17 的全部 17 个既有测试与守卫文件：
  - `DrawingToolTypeCaseIterableTests.swift`、`DrawingUndoStackTests.swift`、`DrawingToolStyleMatrixTests.swift`、`DrawingToolStyleMatrixGuardTests.swift`、`DrawingObjectStyleEditTests.swift`、`DrawingNodeGeometryTests.swift`、`DrawingDefaultStyleSanitizeTests.swift`、`DrawingEditDurabilityGateTests.swift`、`DrawingEditRouterTests.swift`、`NodeDragPreconditionsTests.swift`、`UpdateDrawingAnchorTests.swift`、`DefaultDrawingInputControllerTests.swift`、`TrendLineEditRouterTests.swift`、`DrawingLabelLayoutTests.swift`、`TrainingEngineDrawingSessionTests.swift`、`ChartContainerViewDrawingSessionTests.swift`、`KLineViewCompileTests.swift`

**Interfaces:**
- Consumes: `GoldenRatioTool`, `WaveRulerTool`.
- Produces:
  - `DrawingStyleAvailability.defaultRenderableSubType(for toolType: DrawingToolType) -> LineSubType`
  - `DrawingDefaultStyle.projected(for toolType: DrawingToolType) -> DrawingDefaultStyle`（回落 `defaultRenderableSubType(for: toolType)`，不改写规范 `defaultStyle`，不夹取 `thickness`）
  - 四集扩展为 7 工具 `[.horizontal, .trend, .channel, .rect, .polyline, .golden, .wave]`

- [ ] **Step 1: 先更新 17 项既有测试/守卫文件并补充 D149/Q18 双半与 `projected(for:)` 断言**

逐一完成 Spec §3 行 #1–#17 同步：
1. 将所有以 `.golden` 作为「未实现/未登记工具桩」的测试（#2, #5–#13, #15–#17）全部迁至 P2b 未实现工具 `.cycle`（确保仍验证「表外工具宽松加载 / UI 与编辑 fail-closed」原语义）。
2. 更新四集断言为 7 工具 `[.horizontal, .trend, .channel, .rect, .polyline, .golden, .wave]`（#1, #3, #5, #6, #13, #17）。
3. `DrawingToolStyleMatrixGuardTests.swift:28`：`styleRules[` 查表次数从 `5` 更新为 `6`，保持 `t2b_validityPredicateNotUsedByUI` 四文件精确集合不变（#4）。
4. `DrawingToolStyleMatrixTests.swift`：更新表外工具 `6` 个（`6*3==18`, `6*12==72`），补充 `.golden` 与 `.wave` 逐格断言：`renderableLineSubType` & `uiLineSubTypeEnabled`（`.ray/.segment` true, `.straight` false）、`defaultRenderableSubType == .segment`、`labelModeEnabled`（`.hidden/.left/.right` true, `.show` false，`.ray` 下 `.left` 仍 true）、`hasAnyEnabledLabelMode == true`（#3）。
5. `DrawingDefaultStyleSanitizeTests.swift` & `DrawingObjectStyleEditTests.swift`：补齐 D149/Q18 双半与 Review Focus #2——`defaultStyle` 为 `.straight + .left` 时 `projected(for: .golden)` 与 `projected(for: .wave)` 返回 `.segment + .left`（`.straight + .show` 返回 `.segment + .hidden`），而 `.horizontal`/`.trend`/`.channel` 仍保持 `.straight` 不受污染；`projected(for: .golden)` 不夹取越域 `thickness`（如 `thickness = 0` 保留给 `withStyle` 拒收）；`DrawingSession` 在 `.horizontal(.straight + .left)` ↔ `.golden` 切工具后 `defaultStyle` 规范值无损往返；`.golden`/`.wave` 的 `.straight` 被 `withStyle` 拒返回 `nil`，`.ray + .left` 原样保留（#5, #7）。
6. `DefaultDrawingInputControllerTests.swift`：补充 `.golden`（1 锚 false, 2 锚 true）与 `.wave`（1/2 锚 false, 3 锚 true），未实现 `.cycle` 恒 false（#12）。
7. `DrawingLabelLayoutTests.swift`：补充断言 `.golden`/`.wave` 在旧 `DrawingLabelLayout.labelContent` 下返回 `nil`（与水平线严格解耦）（#14）。
8. `DrawingEditDurabilityGateTests.swift`（`L8` 契约）：将未实现桩迁至 `.cycle`，并追加 `.golden` 与 `.wave` 已注册在 `DrawingToolRegistry.tools` 且可被 `DrawingHitTester.firstHit` 命中的正向校验（#8）。

- [ ] **Step 2: 运行 host `swift test` 验证红灯**

Run: `TMPDIR=/tmp CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache swift test --disable-sandbox --package-path ios/Contracts`
Expected: FAIL（`defaultRenderableSubType` 未定义、`projected(for:)` 仍硬编码 `.straight`、四集仍为 5 工具）。

- [ ] **Step 3: 修改 5 个核心生产文件**

1. `DrawingStyleAvailability.swift`：为 `ToolStyleRules` 增加 `let defaultRenderableSubType: LineSubType`（现有 5 工具填 `.straight`）；新增 `goldenWaveLineSubTypeEnabled`、`goldenWaveLabelModeEnabled`、`defaultRenderableSubType(for:)`，并在 `styleRules` 注册 `.golden` 与 `.wave` 两行。
2. `DrawingEnums.swift:60-68`：`projected(for:)` 中将 `out.lineSubType = .straight` 替换为 `out.lineSubType = DrawingStyleAvailability.defaultRenderableSubType(for: toolType)`（保持不夹取 `thickness`）。
3. `DrawingToolRegistry.swift`：加入 `.golden: GoldenRatioTool()`、`.wave: WaveRulerTool()`。
4. `Models.swift:46`：`implemented` 扩为 `[.horizontal, .trend, .channel, .rect, .polyline, .golden, .wave]`（⛔ 绝不碰第 7 行 `CONTRACT_VERSION`）。
5. `DrawingNodeGeometry.swift:33`：`toolsWithNodes` 扩为 7 工具并更新注释（保留 P2b 无节点提醒）。

- [ ] **Step 4: 运行全量 host `swift test` 验证转绿**

Run: `TMPDIR=/tmp CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache swift test --disable-sandbox --package-path ios/Contracts`
Expected: PASS（Swift Testing 与 XCTest 均 0 failures）。

- [ ] **Step 5: 提交 Task 4**

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingStyleAvailability.swift \
  ios/Contracts/Sources/KlineTrainerContracts/Models/DrawingEnums.swift \
  ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingToolRegistry.swift \
  ios/Contracts/Sources/KlineTrainerContracts/Models/Models.swift \
  ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingNodeGeometry.swift \
  ios/Contracts/Tests/KlineTrainerContractsTests/
git commit -m "feat(drawing): generalize projected(for:) fallback and register golden/wave across 4 registries"
```

---

### Task 5：多节点拖动、零迁移三路径持久化往返与同周期不变量集成测试（D172 + D173 + §4.1）

**Files:**
- Create: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/GoldenWaveIntegrationTests.swift`
- Create: `ios/Contracts/Tests/KlineTrainerPersistenceTests/GoldenWavePersistenceRoundtripTests.swift`

**Interfaces:**
- Consumes: `DrawingNodeGeometry`, `DrawingNodeDrag`, `TrainingEngine.updateDrawingAnchor`, `TrainingEngineInteractionTests.engineMultiPeriod()`, `DrawingEditRouter`, `DefaultAppDB`, `PendingTrainingRepositoryImpl`, `PendingReplayRepositoryImpl`, `ReviewArchiveRepositoryImpl`.

- [ ] **Step 1: 编写 `GoldenWaveIntegrationTests.swift` 与 `GoldenWavePersistenceRoundtripTests.swift`**

1. `GoldenWaveIntegrationTests.swift`（`KlineTrainerContractsTests`；承接 Spec §4.1 行 5 的黄金率/波浪尺多节点投影、近邻命中与拖动场景，既有 `DrawingNodeDragGeometryTests` 保持不变）：
   - 节点投影与近邻命中：`.golden` 2 锚与 `.wave` 3 锚（`.segment`/`.ray`）`marks` 精确等于 `indexToX`/`priceToY`；混在屏/出屏锚点产 `.proxy` 且 `hitTestNode` 返回原下标；近邻节点歧义返回较近者。
   - 多节点拖动（`DrawingNodeDrag.draggedAnchor` + `DrawingEditRouter.commitPendingAndSelect` + `TrainingEngine.updateDrawingAnchor`）：
     - 黄金率：拖 `p1` 跨过 `p2.price` 翻转 `0`/`1.0` 方向，拖至与 `p2` 同价或 `.segment` 下同 x 被 `draggedAnchor` 自动夹回最后合法邻位（`isVisible == true`）；
     - 波浪尺：拖 `p1`/`p2` 跨过对方价位实时反转第一浪与竖线/比例投射方向；拖 `p1` 至 `p2.price`（零幅第一浪）被 `draggedAnchor` 夹回合法邻位；拖 `p3` 平移 `0` 基准位并重算 9 档价位。
   - 同周期不变量（`TrainingEngineInteractionTests.engineMultiPeriod()` + `.toSmaller`）：
     - `.golden` 落 1 锚 / `.wave` 落 2 锚（未成形）→ 切周期 `upperPanel.period` 真从 `.m60` 切到 `.m15`、`pendingAnchors.isEmpty`、`activeDrawingTool` 保留；
     - 已提交 `.m60` 黄金率/波浪尺切周期后随 `.m60` 迁至另一面板渲染。
   - 样式切换生命周期：默认 `.straight + .left` 下激活 `.golden` → 落 2 锚自动提交与自动选中 → 落库线为 `.segment + .left`，同时 `drawingSession.defaultStyle.lineSubType` 仍为 `.straight`；切换选中线至 `.ray` 可用，`applyStyle(.straight)` 被拒，选中删除走普通二选一与 `undo` 恢复。
2. `GoldenWavePersistenceRoundtripTests.swift`（`KlineTrainerPersistenceTests`）：
   - 验证 `CONTRACT_VERSION == "1.15"` 且迁移后 `PRAGMA user_version == 8`。
   - `.golden`（2 锚，`.segment` & `.ray` + `.left` & `.right`）与 `.wave`（3 锚，`.segment` & `.ray` + `.left` & `.right`）分别经：
     - `finalize`（`DefaultAppDB.insertRecord` / `loadRecordBundle`）
     - `pending`（`PendingTrainingRepositoryImpl` & `PendingReplayRepositoryImpl`）
     - `review`（`ReviewArchiveRepositoryImpl` `saveWorking` / `commitSaved` / `loadArchive`）
     三条路径存→读→逐字段（含 `id` / `toolType` / `period` / `lineSubType` / `lineStyle` / `thickness` / `colorToken` / `labelMode` / `locked` 与全部 `anchors` 的 `period` / `candleIndex` / `price`）深度相等往返。

- [ ] **Step 2: 运行测试确认真实行为（如有缺口则修正对应生产逻辑）**

Run: `TMPDIR=/tmp CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache swift test --disable-sandbox --package-path ios/Contracts --filter "GoldenWaveIntegrationTests|GoldenWavePersistenceRoundtripTests"`
Expected: PASS（0 failures；若发现任一退化边界漏夹或字段漂移，先按 TDD 补修生产代码再重测）。

- [ ] **Step 3: 运行全量 host `swift test` 确认无回归**

Run: `TMPDIR=/tmp CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache swift test --disable-sandbox --package-path ios/Contracts`
Expected: PASS（0 failures）。

- [ ] **Step 4: 提交 Task 5**

```bash
git add ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/GoldenWaveIntegrationTests.swift \
  ios/Contracts/Tests/KlineTrainerPersistenceTests/GoldenWavePersistenceRoundtripTests.swift
git commit -m "test(drawing): add node-drag, 3-path persistence roundtrip and period-switch tests for golden/wave"
```

---

### Task 6：UIKit 渲染与交互收口 — `KLineView+Drawing` 两列标注、`DrawingTypeOverlay` 紧凑单行 7 图标与 Catalyst UIKit 测试（D170 后半 + D171 后半）

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/KLineView+Drawing.swift:31-55`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/DrawingTypeOverlay.swift:26-103`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Render/DrawingTapHitShieldTests.swift:178-215`（及末尾 `#if canImport(UIKit)` 测试区）
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawDrawingsDispatchTests.swift:482-601`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Render/ChartContainerViewDrawingSessionTests.swift`（末尾补 2 锚/3 锚端到端交互测试）

**Interfaces:**
- Consumes: `DrawingRatioLabelLayout.batch(for:mapper:)`, `DrawingRatioLabelLayout.layout(...)`, `DrawingRatioLabelLayout.ratioFontSize(from:)`, `DrawingColorResolver.resolve(_:scheme:)`, `DrawingToolType` 7 工具集.

- [ ] **Step 1: 先补充 §3 #18/#19 及 UIKit-gated 测试**

1. `DrawingTapHitShieldTests.swift`：
   - 在 `splitBarsCarryD19D24`（`:182-186` 后）追加 `#expect(overlay.contains("\"黄金率\""))` 与 `#expect(overlay.contains("\"波浪尺\""))`；
   - 在 `#if canImport(UIKit)` 区新增：使用 `ImageRenderer` 在 `390pt`（外层容器可用宽 `374pt`，内行 `354pt`）与 `430pt`（容器可用宽 `414pt`，内行 `394pt`）宽下真实渲染 `DrawingTypeOverlay(activeTool: .golden, ...)`，校验容器不换行、测得宽度 `<= 374pt`、高度与 5 工具期一致（`<= 45pt`）、所有图标在容器内不越界，并校验 `ChartPanelsContainer` 在 7 工具展开态下两面板屏蔽罩 `session.shield` 完整覆盖（说明：既有 `DrawingLayoutInvariantTests` 直接渲染生产 `ChartPanelsContainer` + `DrawingTypeOverlay`，无需修改即可自动复验四态容器 `frame` 不变）。
2. `DrawDrawingsDispatchTests.swift`：
   - 新增 `DrawingTypeOverlay(activeTool: .golden/.wave, ...)` 与 `DrawingStyleParams(..., toolType: .golden/.wave, ...)` 实例化与状态验证；
   - 新增黄金率（`.segment` + `.right`、`.ray` + `.right`）与波浪尺（`.segment` + `.right`、`.ray` + `.left`）亮/暗模式真实 `CGContext` bitmap 像素级渲染测试：
     - 黄金率+标注在右/左画出的非透明像素显著多于 `.hidden`（证明双列文字真绘出且无越界）；
     - **Review Focus #4（恒定虚线正交像素验证）**：波浪尺设 `lineStyle = .solid`、`thickness = 1`、`.segment` 模式，统计连接线 `p1-p2` 与第 0 根横线路径像素实像素占比落在 `55%...75%`（`[6, 3]` 虚线节奏），而第 1.0 档比例线与竖线为 `100%` 连续实线像素；对照组设 `lineStyle = .dash2`（`[2, 3]` 占空比 `40%`）验证第 0 根横线仍保持 `55%...75%`（不退化成 `< 50%`），而第 1.0 档比例线实像素占比 `< 50%`。
3. `ChartContainerViewDrawingSessionTests.swift`：
   - 新增端到端点击落锚测试：激活 `.golden` 连点 2 锚 → 第 1 锚留 `pendingAnchors.count == 1`、第 2 锚提交入 `drawings` 并自动选中且默认线型投影为 `.segment`；激活 `.wave` 连点 3 锚 → 第 1/2 锚留 `pendingAnchors` 不提交、第 3 锚提交入 `drawings` 并自动选中。

- [ ] **Step 2: 更新 `KLineView+Drawing.swift` 与 `DrawingTypeOverlay.swift`**

1. `KLineView+Drawing.swift`：在 `drawDrawings` 既有 `.horizontal` 块之后新增 `.golden` / `.wave` 分支：
   - 调用 `DrawingRatioLabelLayout.batch(for: drawing, mapper: mapper)`；
   - 使用 `UIFont.monospacedDigitSystemFont(ofSize: DrawingRatioLabelLayout.ratioFontSize(from: drawing.fontSize), weight: .regular)` 与 `DrawingColorResolver.resolve(drawing.textColorToken, scheme: scheme)` 构建 `attrs`；
   - 调用 `DrawingRatioLabelLayout.layout(...)`（`measure` 使用 `(text as NSString).size(withAttributes: attrs)`），并用 `UIGraphicsPushContext(ctx)` + `defer { UIGraphicsPopContext() }` 机械绘制每行的 `row.ratioText` 与 `row.priceText`。
2. `DrawingTypeOverlay.swift`：
   - 将工具数组扩为 `[DrawingToolType.horizontal, .trend, .channel, .rect, .polyline, .golden, .wave]`；
   - 按 D171 改用 `HStack(spacing: 6)`、按钮 `.frame(width: 36, height: 32)`、`.padding(.horizontal, 10)`、`.padding(.vertical, 6)`、`Spacer(minLength: 0)`（保留右侧 `⇅` `32×32`）；
   - 添加 `.golden` 与 `.wave` `Canvas`（`16×16`）图标与 `.accessibilityLabel("黄金率")` / `"波浪尺"`，严守零 `activeDrawingTool` 与 `isLit` 三元。

- [ ] **Step 3: 运行 host `swift test` 验证守卫与宿主测试全绿**

Run: `TMPDIR=/tmp CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache swift test --disable-sandbox --package-path ios/Contracts`
Expected: PASS（0 failures；UIKit-gated 真实执行将在 Task 7 Catalyst 门完成）。

- [ ] **Step 4: 提交 Task 6**

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/Render/KLineView+Drawing.swift \
  ios/Contracts/Sources/KlineTrainerContracts/UI/DrawingTypeOverlay.swift \
  ios/Contracts/Tests/KlineTrainerContractsTests/Render/DrawingTapHitShieldTests.swift \
  ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawDrawingsDispatchTests.swift \
  ios/Contracts/Tests/KlineTrainerContractsTests/Render/ChartContainerViewDrawingSessionTests.swift
git commit -m "feat(drawing): wire two-column ratio label dispatch and compact 7-tool DrawingTypeOverlay"
```

---

### Task 7：三项 iOS 验证门、Catalyst 基线同步、并行隔离核查、L2 Pre-PR Review 与开 PR

**Files:**
- Modify: `.github/scripts/catalyst-uikit-baseline.txt`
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

1. 清理 `/tmp/catalyst-p2a.xcresult`，使用独立 `mktemp -d` `-derivedDataPath` 运行：
```bash
rm -rf /tmp/catalyst-p2a.xcresult
CATALYST_DD=$(mktemp -d)
cd ios/Contracts && xcodebuild test \
  -scheme KlineTrainerContracts-Package \
  -destination 'platform=macOS,variant=Mac Catalyst' \
  -only-testing:KlineTrainerContractsTests \
  -derivedDataPath "$CATALYST_DD" \
  -resultBundlePath /tmp/catalyst-p2a.xcresult 2>&1 | tee /tmp/catalyst-p2a.log
```
2. 同步基线与闸门夹具：
   - `python3 .github/scripts/uikit-expected-tests.py > .github/scripts/catalyst-uikit-baseline.txt`
   - 若新增测试数跨过既有 `catalyst-total-baseline.txt` 容差（或 UIKit-gated 行数变化），同步更新 `catalyst-total-baseline.txt`、`fixtures/pass-main-current.log`、`fixtures/all-passed.tests.json` 与 `catalyst-gate.test.sh`（参照 P1c-6 提交 `0291cd76` / `4d125f02` 的同步格式）。
3. 校验两道闸门全绿：
```bash
bash .github/scripts/catalyst-gate.sh /tmp/catalyst-p2a.log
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
  CODE_SIGNING_ALLOWED=NO 2>&1 | tee /tmp/app-build-p2a.log
grep -F "** BUILD SUCCEEDED **" /tmp/app-build-p2a.log
```
Expected: exit 0，输出 `** BUILD SUCCEEDED **`。

- [ ] **Step 4: 并行隔离禁区检查并提交基线同步**

1. 运行 `git diff --name-only origin/main..HEAD` 验证零禁止路径（无 `backend/**`、`docs/runbooks/**`、`docs/governance/**`、`kline_trainer_*`、训练组读取相关 5 文件改动，且 `Models.swift` 中 `CONTRACT_VERSION == "1.15"`）。
2. 提交 `.github/scripts/` 同步文件：
```bash
git add .github/scripts/
git commit -m "chore(ci): sync Catalyst baselines for P2a golden/wave UIKit tests"
```

- [ ] **Step 5: L2 Pre-PR Review（`review-routing` V1.7.1）与推送开 PR**

1. 按 `review-routing` V1.7.1 使用 OMP 只读模式（`--no-tools --tools read,grep,glob`，临时 `/tmp/` `runtime_overlay` YAML，L2 候选 `[go_glm53, codex_sol_medium, kimi_k31_pro_high]`）对分支完整 diff（`62d4cb7f..HEAD`）与三项验证实测证据发起独立 Pre-PR Review。
2. 若出现 Critical/Major 阻塞项，修复并重跑受影响验证门后复用同一评审员复审，直至 `PASS`。
3. 清理临时 `/tmp` 产物，推送 `drawing/p2a-golden-wave` 至 `origin` 并创建指向 `main` 的 PR（PR 描述附带 `Review:` 最终 PASS 记录（含 reviewed commit SHA）与三项验证汇总）。
