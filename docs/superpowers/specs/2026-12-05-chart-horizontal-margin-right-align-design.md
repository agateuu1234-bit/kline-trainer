# B1 设计规范：K 线画布左右安全留白与少根数周期右对齐修复

- **日期**：2026-12-05
- **分支**：`feat/chart-horizontal-margin-right-align`（基于 `origin/main` `94bcc643`）
- **Workflow**：`W3`（已对齐用户确认口径 `1A / 2A / 3A` → Spec 与独立 L2 评审 → Plan 与独立 L2 评审 → TDD 实施与全量门禁 → Pre-PR 独立 L2 评审）

---

## 1. 背景与根因

### 1.1 痛点 1 · K 线左右贴屏边缘
现状 `RenderStateBuilder.geometryCore` 计算 `candleStep = mainFrameWidth / CGFloat(target)`，`makeViewport` 在 `pixelShift == 0` 时使 `CoordinateMapper.indexToX(startIndex) == 0`。
- 最左可见根中心落在 `x = 0`（左半实体被裁剪在画布外），最右根中心落在 `W - candleStep`（右边框距屏边仅 `0.65 * candleStep < 1 * candleWidth`）。
- 实盘观察最左/最右极值 K 线与操作选点受屏幕边缘贴边干扰明显。

### 1.2 痛点 2 · 少根数周期右侧大块空洞且拉不动
现状 `RenderStateBuilder.geometryCore` 定义：
```swift
let visibleCount = min(target, candleCount)
let baseStartIndex = currentIdx - (visibleCount - 1)
let upperBound = max(0, baseStartIndex)
```
当已揭示根数 `revealedCount = currentIdx + 1 < target`（例如月线/周线总根数不足默认 `80`，或任何周期开局早期 tick `currentIdx < target - 1`）时：
- `baseStartIndex <= 0` → `upperBound == 0`；
- `makeViewport` 命中 `startIndex == upperBound` 将 `pixelShift` 强制归 `0`；
- `offsetBounds` 返回 `[0, 0]`。
结果所有已揭示 K 线全部挤在画布最左侧，右侧留下整片不可滚动的空白区域，违背交易图表「最新 K 线位于右侧操作视觉锚点」的常识预期。

---

## 2. 已确认设计决策（1A / 2A / 3A）

### 2.1 左右非对称安全留白（真机实测定版：左 0 槽贴边 + 右 4 根 K 线宽留白）
- **决策**：总宽划分为 `target + 4` 槽位（左侧 0 空槽 + 右侧 4 空槽；`leftPaddingSlotCount = 0`，`rightPaddingSlotCount = 4`，`horizontalPaddingSlotCount = 4`），首尾中心再各内缩 `0.5` 槽位以完整展示蜡烛实体不被边缘裁切：
  - `candleStep = mainFrameWidth / CGFloat(target + 4)`
  - `leftMargin = 0.5 * candleStep`
  - `rightMargin = 4.5 * candleStep`
- **演进说明**：首版曾采用左右对称 `1.5 * candleStep`（`target + 2` 槽位）；真机实盘验证后，因为左侧历史 K 线可自由左滑查看，左侧无需额外空槽浪费宽度，而右侧最新 K 线旁留 1 根空间仍偏紧，故按用户真机反馈调整为 **左 0 空槽 + 右 4 根 K 线宽度留白**。
- **几何性质**（`candleWidth = 0.7 * candleStep`）：
  - 静息态满屏（`offset == 0` 且 `revealedCount >= target`）：
    - 最左根中心 `x = 0.5 * step`，实体左边界 `0.15 * step`（贴近左侧屏边且实体不被半截裁切）。
    - 最右根中心 `x = (target - 1 + 0.5) * step = (target - 0.5) * step = W - 4.5 * step`，实体右边界 `W - 4.15 * step`（距右侧边缘净空白 `4.15 * step >= 4.0 * step`，即完整 ≥ 4 根 K 线宽度）。
  - 拖动亚像素偏移期间（`scrollShift ∈ [0, step)`）：
    - 最右半根中心 `< W - 3.5 * step`，实体右边界 `< W - 3.15 * step < W`，全程不贴/不越右边缘。

### 2.2 少根数周期右对齐与手势不变量（方案 2A）
- **决策**：当 `revealedCount = currentIdx + 1 <= target` 时，最新根 `currentIdx` 默认锚定在右侧安全边线 `W - 4.5 * step`，未发生/缺失的历史空白自然留在左侧；左右平移手势保持硬钳 `offset == 0`（无假滚动、无右推越界、严守禁前窥）。双指缩放仍可用，一旦放大使 `target < revealedCount` 即自动解锁历史滑动与最老边橡皮筋回弹。
- **关键理由**：本仓 `offset > 0` 语义为 K 线向右平移（`pixelShift` 增大）；若在右对齐态允许向右拖动阻尼，会把已停在右安全线的少数 K 线推向甚至推出右屏边。保持 `offsetBounds = [0, 0]`、`bounceEdges = []` 与既有 E6 硬钳语义一致。
- **已否决备选**：`2B`（允许少根数向右小幅橡皮筋）会破坏右安全留白与既有 E6 单边约束。

### 2.3 全幅 `mainChartFrame` 与单一坐标真相（方案 3A）
- **决策**：保持 `ChartPanelFrames.split` 全幅 `mainChartFrame`、`ChartViewport` 公开结构与 `CoordinateMapper` / `IndicatorMapper` 映射公式不变；左右留白与少根数右对齐完全经 `RenderStateBuilder` 的 `candleStep` 与 `pixelShift` 注入，不在主/副图额外加内缩裁剪框。
- **效果**：水平价格网格、左缘价签/量签/MACD 0 轴、右上周期角标、十字光标横线、买卖标记、11 种画线工具及 P4 放大镜全部继续全幅铺展且经同一 `CoordinateMapper` 自动对齐；垂直时间网格线自动随 K 线右对齐，不在左侧空白区画伪竖线。
- **左侧空白区行为不对称说明（2A 显式接受）**：在少根数右对齐面板的左侧空白区内，长按十字光标通过 `CrosshairLayout.snappedCandleIndex` 钳制吸附到最老一根可见 K 线（`candles.startIndex`）；而画线落点 `DefaultDrawingInputController.tapToAnchor` 按 fail-closed 原则在 `nearestIndex < vp.startIndex` 时返回 `nil`（不生成无效越界锚点）。两者均符合各自交互契约，不在本次改动中强行拉齐。

---

## 3. 数学模型与不变量

### 3.1 `RenderStateBuilder` 共享几何公式（单一真相）

引入静态几何助手（`internal`，供 `RenderStateBuilder` 与 `PinchZoomModel` 共用）：
```swift
static let leftPaddingSlotCount = 0
static let rightPaddingSlotCount = 4
static let horizontalPaddingSlotCount = leftPaddingSlotCount + rightPaddingSlotCount
static let leftSafeMarginSteps: CGFloat = CGFloat(leftPaddingSlotCount) + 0.5
static let rightSafeMarginSteps: CGFloat = CGFloat(rightPaddingSlotCount) + 0.5

static func candleStep(mainFrameWidth: CGFloat, targetVisibleCount: Int) -> CGFloat {
    mainFrameWidth / CGFloat(targetVisibleCount + horizontalPaddingSlotCount)
}

static func leftMargin(candleStep: CGFloat) -> CGFloat {
    candleStep * leftSafeMarginSteps
}

static func rightMargin(candleStep: CGFloat) -> CGFloat {
    candleStep * rightSafeMarginSteps
}
```

`GeometryCore` 结构与计算：
```swift
struct GeometryCore: Equatable, Sendable {
    let baseStartIndex: Int   // currentIdx - (target - 1)
    let upperBound: Int       // max(0, baseStartIndex)
    let candleStep: CGFloat   // mainFrameWidth / CGFloat(target + 4)
    let leftMargin: CGFloat   // 0.5 * candleStep
    let visibleCount: Int     // min(target, candleCount)
}
```
其中 `geometryCore(mainFrameWidth:rawVisible:candleCount:currentIdx:)`：
1. `target = rawVisible > 0 ? rawVisible : defaultVisibleCount`（要求 `target >= 1`）。
2. `visibleCount = min(target, candleCount)`。
3. `step = candleStep(mainFrameWidth: mainFrameWidth, targetVisibleCount: target)`。
4. `leftMargin = leftMargin(candleStep: step)`。
5. `baseStartIndex = currentIdx - (target - 1)`（**关键修复**：使用 `target` 而非 `visibleCount`；当 `candleCount < target` 时也能正确产生负 `baseStartIndex`，给出右对齐所需的空槽数 `-baseStartIndex`）。
6. `upperBound = max(0, baseStartIndex)`。

> **安全边界校验**：`offsetBounds` 必须保留 `guard core.visibleCount > 0, core.candleStep.isFinite, core.candleStep > 0, core.upperBound > 0`；当 `candleCount == 0` 时 `visibleCount == 0` 立即退化为 `[0, 0]`，不触发 `baseStartIndex` 计算伪非零边界。

### 3.2 `makeViewport` 推导与 `pixelShift` 分解

设 `wholeShift = Int((panelState.offset / candleStep).rounded(.down))`，`startIndex = min(max(baseStartIndex - wholeShift, 0), upperBound)`：

```swift
let rightAlignShift = CGFloat(max(0, -baseStartIndex)) * candleStep
let scrollShift: CGFloat
if startIndex == upperBound {
    scrollShift = 0
} else if startIndex == 0 {
    let maxOffset = roundTripEdge(integer: baseStartIndex, step: candleStep)
    scrollShift = panelState.offset > maxOffset ? panelState.offset - maxOffset : 0
} else {
    scrollShift = panelState.offset - CGFloat(wholeShift) * candleStep
}
let pixelShift = core.leftMargin + rightAlignShift + scrollShift
let sliceEnd = min(startIndex + visibleCount, currentIdx + 1)
```

> **分支顺序硬约束**：`if startIndex == upperBound` 必须先于 `else if startIndex == 0` 判断！否则当 `upperBound == 0`（少根数或恰好 80 根）且传入正 `offset` 时，`baseStartIndex <= 0` 会使 `maxOffset <= 0`，错误进入最老边 overscroll 分支把 K 线向右推出右侧屏边。

### 3.3 全场景矩阵验证（设 `target = 80`，`W = 840`，则 `step = 10`，`leftMargin = 5`，`rightMargin = 45`，右安全中心 = `W - 45 = 795`）

| 场景（已揭示 `currentIdx + 1` / `candleCount`） | `baseStartIndex` | `upperBound` | `startIndex` (`offset=0`) | `rightAlignShift` | `pixelShift` (`offset=0`) | 最左根 `x` | 最新根 `currentIdx` `x` | `offsetBounds` / `bounceEdges` |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| 1 根（`c=1, idx=0` 或 `c=200, idx=0`） | `-79` | `0` | `0` | `790` | `795` | `795` | `795` (`W - 4.5*step`) | `[0, 0]` / `[]` |
| 10 根（`c=10, idx=9` 或 `c=200, idx=9`） | `-70` | `0` | `0` | `700` | `705` | `705` | `795` (`W - 4.5*step`) | `[0, 0]` / `[]` |
| 79 根（`c=79, idx=78` 或 `c=200, idx=78`） | `-1` | `0` | `0` | `10` | `15` | `15` | `795` (`W - 4.5*step`) | `[0, 0]` / `[]` |
| 80 根（`c=80, idx=79` 或 `c=200, idx=79`） | `0` | `0` | `0` | `0` | `5` | `5` (`0.5*step`) | `795` (`W - 4.5*step`) | `[0, 0]` / `[]` |
| 81 根（`c=200, idx=80`，`offset=0`） | `1` | `1` | `1` | `0` | `5` | `5` (`0.5*step`) | `795` (`W - 4.5*step`) | `[0, 10]` / `[.max]` |
| >80 根（`c=200, idx=150`，`offset=0`） | `71` | `71` | `71` | `0` | `5` | `5` (`0.5*step`) | `795` (`W - 4.5*step`) | `[0, 710]` / `[.max]` |
| >80 根最老边（`c=200, idx=150`，`offset=710`） | `71` | `71` | `0` | `0` | `5` | `5` (`0.5*step`) | `795`（idx `79`） | 同上 |
| >80 根最老边 overscroll（`offset=710+d`） | `71` | `71` | `0` | `0` | `5 + d` | `5 + d` | `795 + d`（idx `79`） | 仅最老边可弹 |
| 短周期放大解锁（`c=30, target=20, idx=29`） | `10` | `10` | `10` | `0` | `step*0.5` | `0.5*step` | `W - 4.5*step` | `[0, 10*step]` / `[.max]` |

- **79 → 80 → 81 连续性**：三帧中最新根坐标恒为 `795`（`W - 4.5 * step`），零像素跳变；`slice` 末根恒等于 `currentIdx`（`sliceEnd = currentIdx + 1`），严格禁前窥。
- **负 offset 防前窥**：任意 `offset < 0` 均落 `startIndex == upperBound` 且 `scrollShift == 0`，最新根锁定在 `W - 4.5 * step`，`slice` 绝不越过 `currentIdx`。

### 3.4 `PinchZoomModel.rezoomOffset` 同步公式

`CoordinateMapper.indexToX(i)` 在未饱和区间满足连续模型：
`x(u) = (u - startIndex) * step + pixelShift`
当 `offset` 处于非饱和区间（`0 < startIndex < upperBound`）或无右对齐偏移时：
`x_after(u) = (u - (baseStartIndex_new - offset' / newStep)) * newStep + newLeftMargin`
`= newLeftMargin + (u - currentIdx + newCount - 1) * newStep + offset'`

令 `x_after(u_before) == focusX`，得：
```swift
public static func rezoomOffset(viewport: ChartViewport, currentIdx: Int,
                                focusX: CGFloat, newCount: Int,
                                mainWidth: CGFloat) -> CGFloat {
    let uBefore = CGFloat(viewport.startIndex)
        + (focusX - viewport.pixelShift) / viewport.geometry.candleStep
    let newStep = RenderStateBuilder.candleStep(mainFrameWidth: mainWidth, targetVisibleCount: newCount)
    let newLeftMargin = RenderStateBuilder.leftMargin(candleStep: newStep)
    return (focusX - newLeftMargin) - (uBefore - CGFloat(currentIdx) + CGFloat(newCount) - 1) * newStep
}
```
验证：
1. **右安全线焦点**（`focusX = W - 4.5 * step_old`、`offset = 0` 满屏非饱和、`uBefore = currentIdx`）：
   `focusX - newLeftMargin` 若从旧右安全线推算会有 `4.5 * (newStep - step_old)` 偏差，因此 **autoTracking 模式继续由 `TrainingEngine.applyPinch` 显式置 `offset = 0` 右锚**（使最新根缩放前后恒停在 `W - 4.5 * newStep`）；在 `freeScrolling`/`drawing` 模式下，焦点 `uBefore` 对应的任意已揭示 K 线经 `rezoomOffset` 后满足 `x_after(uBefore) == focusX` 且 `N' == N` 时 `offset' == 存量 offset`（精确恒等）。
2. **少根数缩放与「饱和 > focus」边界**：`rezoomOffset` 不做二次钳制（遵循 `PinchZoomModel` 既有「饱和 > focus」契约）。
   - 在已满屏或自由滚动区间内，`N' == N` 时对内段、最新边 pin 与最老边 pin 三种起始状态均满足 `offset' == 存量 offset`（精确恒等）；
   - 在少根数右对齐态（`revealedCount <= target`）进入 `freeScrolling` 缩放时，`rezoomOffset` 产生的存储 `offset` 可能暂时落在 `[0, maxOffset]` 外（例如对左侧空白区或临界缩放情形），但 `makeViewport` 渲染端通过 `upperBound == 0` 与 `scrollShift = 0` 保证「饱和 > focus」下的右对齐与禁前窥结果准确（即最新根锁定右安全线、不前窥），且下一次 `beginPan`（E1/E2）或 `endPan`（D3）会自动归一化存储 `offset`。
   - 例外情形：`c = 10, currentIdx = 9` 从 `80` 放大到 `20` 时，`newBase = 9 - 19 = -10 <= 0` → `upperBound == 0`，10 根 K 线在缩放后仍精确右对齐且禁前窥；而 `c = 30, currentIdx = 29` 从 `80` 放大到 `20` 时，`newBase = 10 > 0`，`offsetBounds` 自动变为 `[0, 10 * newStep]` 解锁滚动！

---

## 4. 下游消费者审计

逐一核对必读代码与下游不变量：
1. **`CoordinateMapper` & `IndicatorMapper`**（`Geometry.swift`）：无需修改。两者的 `indexToX` 均为 `(index - viewport.startIndex) * candleStep + viewport.pixelShift`（按 `displayScale` 舍入）；`xToIndex` 与 `nearestIndex` 均先减 `viewport.pixelShift` 再结合 `indexToX` 校正，往返恒等天然保持。
2. **`MainChartLayout` / `SubChartLayout` / `MarkersLayout`**（`KLineView+Candles/Volume/MACD/Markers.swift`）：全部只读 `mapper.indexToX(index)` 与 `viewport.geometry.candleWidth`，自动跟随留白与右对齐。
3. **`AxisGridLayout`**（`AxisGridLayout.swift`、`KLineView+AxisGrid.swift`）：
   - `priceTicks`、`volumeAxis`、`macdZero`、`periodLabel` 仍铺满 `mainChartFrame`（符合 3A）。
   - `timeTicks` 遍历 `candles`（即已揭示可见切片 `slice`）的绝对索引调 `mapper.indexToX(idx)`，少根数右对齐时垂直网格线精确落在真实 K 线上，不落左侧空白区；标签 `clampedX` 仍在 `[minX, maxX - labelW]` 内防出屏。
4. **`CrosshairLayout`**（`CrosshairLayout.swift`、`KLineView+Crosshair.swift`）：
   - `snappedCandleIndex` 先求最近中心再钳制到 `[candles.startIndex, candles.endIndex - 1]`。少根数右对齐时，在左侧空白区长按会安全吸附到最老一根可见 K 线（`candles.startIndex`），竖线落在其真实中心 `indexToX(snappedIndex)` 上；在右侧 `4.5 * step` 留白区长按会吸附到最新一根（`candles.endIndex - 1`）。
5. **画线输入与 11 种画线工具**（`DefaultDrawingInputController`、`DrawingNodeGeometry`、`DrawingNodeDrag`、`DrawingLoupeGeometry`、`KLineView+Drawing`）：
   - `DefaultDrawingInputController.tapToAnchor` 使用 `mapper.nearestIndex(forX:)` 并检查 `candleIndex >= vp.startIndex && candleIndex < vp.startIndex + vp.visibleCount`。少根数右对齐时，若用户点击最左侧空白区（距最老根超过半根距离，`nearestIndex < vp.startIndex`），会 fail-closed 返回 `nil`，绝不落出不存在的负索引坏锚点！
   - `DrawingNodeDrag` 的 `anchorDelta` 只消费 `candleStep` 与 `mainChartFrame.height`（D134d 全程不碰屏幕投影），`producesRealNode` 消费 `DrawingNodeGeometry.marks`（D137 基于 `indexToX` 与 `mainChartFrame`），两项不变量 100% 保持。
   - `DrawingLoupeGeometry.zoomedMapper` 基于 `sourceViewport.geometry` 与 `focalCandleIndex` 自算放大镜 `pixelShift`，自动兼容新 `candleStep`。
6. **`PanLinkage`**（`PanLinkage.swift`）：
   - `rightEdgeCoverageEnd` / `followerOffset` 只消费 `geometryCore.candleStep`、`geometryCore.visibleCount` 和 `offsetBounds`（`upperBound`），公式已同源复用 `geometryCore` 与 `offsetBounds`，无需修改逻辑。
   - 当少根数周期（如月线）作为 follower 或 leader 且 `upperBound == 0` 时，`offsetBounds == [0, 0]`，`followerOffset` 返回 `0`，不误触发伪位移。

---

## 5. 现有测试基线清点（须在 Spec 明确核对）

经逐文件检索，以下既有测试把旧公式 `candleStep = 800 / 80 = 10` 或 `pixelShift == 0` 写死为金值，将在 TDD 阶段同步更新为新公式金值（不弱化任何边界/单边回弹/禁前窥断言，并额外新增 `W = 840` 整数步长测试及 `1/10/79/80/>80` 完整矩阵测试）：

1. **`RenderStateBuilderTests.swift`**：
   - `geometry()`、`anchorShortHistory()`、`offsetMidScroll()`、`offsetNegative()`、`saturateLeftClamped()`、`saturateRightClamped()`、`saturateLeftExactBoundary()`、`saturateRightExactBoundary()`：更新 `step = 800/84` 与 `pixelShift = 0.5 * step + rightAlignShift + scrollShift` 期望值。
   - `geometryCore_known()`、`offsetBounds_known()`、`offsetBounds_matchesRenderClamp()`、`offsetBounds_minOffsetIsHardClampNotSpring()`、`offsetBounds_degenerate()`、`offsetBounds_earlyTickNoScrollRoom()`、`offsetBounds_spanEqualsUpperBoundStep()`、`offsetBounds_roundTripNonIntegral()`：更新 `step = 800/84`（或 `1000/(vc+4)`）、`baseStartIndex = currentIdx - (target - 1)`，并将原 `pixelShift == 0` 边界 pin 断言更新为 `pixelShift == leftMargin(candleStep:)`（即显式验证 `scrollShift == 0`，保留最新边硬钳无前向间隙与禁前窥语义，不得删弱该断言）。
   - `b4OverscrollOldestEdge()`、`b4OldestEdgePinned()`、`b4InteriorUnchanged()`、`b4EarlyTickPinned()`、`b4NewestEdgePinnedWithScrollSpace()`：更新 `pixelShift == leftMargin + rightAlignShift + scrollShift`（其中 `b4EarlyTickPinned()` 因 `tick=10 < 79` 含 `rightAlignShift = 69 * step` 且 `scrollShift == 0`）。
   - `explicitEightyMatchesGolden()`、`fortyVisible()`、`oneSixtyVisibleSaturates()`、`leftFillWhenDataShort()`、`zeroFallsBackToEighty()`、`endToEndFocusInvariant()`、`backwardScrollReachesOldest()`：更新 `step = W/(target+4)`、右对齐 `pixelShift`（含 `leftMargin + rightAlignShift`）与 focus `fx`。
2. **`PinchZoomModelTests.swift`**：
   - `rightEdgeFocusYieldsZero()`、`midFocusZoomIn()`、`nonzeroOffsetZoomOut()`、`identityCountKeepsOffset()`：测试夹具统一通过 `RenderStateBuilder.candleStep`、`RenderStateBuilder.leftMargin` 与 `RenderStateBuilder.rightMargin` 构造，避免在测试里手写两套边距公式；并新增 `N' == N` 在最新边 pin 与最老边 pin 的精确恒等回归用例。
3. **`TrainingEnginePinchTests.swift`**：
   - `freeScrollingFocusOnFuturePinsToRevealedEdge()`、`freeScrollingFocusInvariantMidTickRevealedCandle()`：更新 `vpBefore/vpAfter.pixelShift` 为含 `leftMargin + rightAlignShift` 的精确值及已揭示 `fx`（`tick=0` 时验证右对齐至 `W - 4.5 * step` 且 `scrollShift == 0`）。
4. **`PanLinkageTests.swift` & `TrainingEnginePanLinkageTests.swift`**：
   - `PanLinkageTests.sameRoundTrip`、`preAxisZeroBucketRoundTripDoesNotCollapse` 与 `TrainingEnginePanLinkageTests.dragUpperDrivesLower`、`dragLowerDrivesUpper`：旧用例传 `offset: 300 / 250 / 50` 依赖 `800 / 80 = 10` 整除才成立 `abs(back - offset) < 1e-6`。应改为使用动态 `30 * step` / `25 * step` / `5 * step`（或整除宽度），以保持「整根步长精确 1:1 往返」的原始测试强度而不降级为 1-step 容差。
5. **`DrawingEdgeTapIntegrationTests.swift` / `ChartContainerViewDrawingSessionTests.swift` / `ChartContainerViewAutoSelectTests.swift` / `DrawingTapHitShieldTests.leftmostMainChartPoint`**（UIKit/Catalyst 集成测试）：
   - `candleCenterX(in:)`、`mainChartPoint(_:)`、`leftmostMainChartPoint(_:)` 及 `ChartContainerViewDrawingSessionTests` 中的若干落点辅助坐标原写法在 `mapper.indexToX(...)` 上错误多加了 `+ candleStep / 2`（`indexToX` 本身已返回 K 线中心）；在少根数右对齐（`TrainingEngine.preview()` `visibleCount == 1`）与 `target + 4` 步长像素对齐下，`+ candleStep / 2` 会跨过相邻半步边界导致 `nearestIndex` 落到未揭示/越界索引并 fail-closed 拒收，修正为直接使用 `.indexToX(...)`（保留所有 `@Test` 名与断言强度）。
6. **`DrawingTapHitShieldTests.swift`**（UIKit/Catalyst 集成测试）：
   - `transparentGutterOutsideVisiblePanelStillCommits_inputLayer`：原采样点 `x = shield.maxX + 4`（`386pt`）在 B1 右侧 4 根 K 线宽留白（`4.5 * candleStep ≈ 20.9pt`，末根中心 `≈ 369pt`）下落在右侧无 K 线的留白区而被 `nearestIndex` fail-closed 拦截；调整为左侧 8pt 透明外边距内的 `shield.minX - 4`（`4pt`），仍严格处于可见面板盾外透明边距内且贴合左零槽最左可见根。
   - `toggleWithIdenticalGeometryEventuallySettles`：`gapPoint.x` 原写法多加 `+ vp.geometry.candleStep / 2` 使坐标右移而落入 `minX == 8pt` 的面板盾内；移除多余 `+ vp.geometry.candleStep / 2`（保留原有 `@Test` 名与 `152` UIKit 基线）。
7. **`KLineViewMarkerResolutionPixelTests.swift`**（UIKit/Catalyst 集成测试）：
   - `viewBounds` 原宽 `400` 在 B1 下使 `candleStep = 400/84 ≈ 4.76pt`，导致 `V8-1` 中 `index 0` 与 `index 2` 中心间距收窄（小于 `5pt` 圆点半径 + `±4px` 采样半径的 `9pt` 联合可达边缘），将 `viewBounds.width` 调为 `840`（`candleStep = 10pt`）以消除抗锯齿边缘串扰。
8. **`NodeDragCandidateTests.swift`**（UIKit/Catalyst 集成测试）：
   - `viewportChangeMidDragUsesCurrentMapperNotCachedBeginMapper`：使用仅含 1 根可见 `.m60` K 线的 `TrainingEngine.preview()`（B1 下右对齐至 `W - 4.5*step`），原正向 `translation.x = +40` 会越出右边界并回夹至 `candleIndex = 0`；改为向左拖动 `CGPoint(x: -40, y: -5)`，在两种宽度下均保持 `.real` 并清晰区分 `deltaIndex`。
9. **`CycleFibTimeRulerIntegrationTests.swift`**（UIKit/Catalyst 集成测试）：
   - `CycleFibTimeRulerUIKitTests.cycleHitRoleAndD32Fallback`：原使用 `engineMultiPeriod()`（`tick = 0`，`.m60` 仅 1 根已揭示 K 线），在旧左贴边下将未来索引 `2/14/26` 画在右侧空白区；B1 右对齐后未来索引落出右屏外，改为注入 `count = 200, tick = 150` 夹具并将锚点置于可见窗内的 `80` / `92`（同步保留全部 `@Test` 名、断言及 `152` UIKit 基线）。

---

## 6. 并行隔离禁区与验证门禁

### 6.1 隔离禁区（严禁修改）
- 轨道 A 隔离文件：`DrawingSession.swift`、`PolylineTool.swift`、`DrawingEditRouter.swift`、`DrawingModeBar.swift`，以及 `RenderStateBuilder.swift` 中草稿/画线/选中态投影逻辑。
- **共享文件 Hunk 隔离纪律**：`RenderStateBuilder.swift` 与轨道 A 共享同一文件；本分支仅允许修改顶部渲染常量段（`~L11-15`）及视口几何段（`~L346-496`：`GeometryCore`、`geometryCore`、`makeViewport` 及其静态助手），严禁触碰 `make` 装配中的草稿/节点选择段、`visibleDrawings`、`applyNodeDragOverride`、`applyTextEditProjection`、`makeNodelessDragPreview`。
- 跨模块隔离：`backend/**`、`Home*`、`Settings*`、`Analytics*`、`Settlement*`、`Models.swift`、`CONTRACT_VERSION`、SQLite 迁移。

### 6.2 验证门禁
- Host `swift test`（含新增左右安全留白、1/10/79/80/>80 右对齐、79→80→81 连续性、禁前窥、`CoordinateMapper` 往返、十字星吸附、空左侧点按 fail-closed、少根数缩放解锁）
- Mac Catalyst `xcodebuild test`、`bash .github/scripts/catalyst-gate.sh`、`bash .github/scripts/catalyst-gate.test.sh`
- iOS App Simulator build（`xcodebuild build`）
- `./scripts/quality-check.sh --swift`

---

## 7. 独立 Spec 评审记录（Review Routing V1.7.1）

```text
Review: Spec docs/superpowers/specs/2026-12-05-chart-horizontal-margin-right-align-design.md
Tier: L2
Reviewer requested: omp / opencode-go / glm-5.3 / high
Runtime observed: provider=opencode-go, model=glm-5.3, stopReason=stop, errors=[], tools=[glob, grep, read]
Reason: W3 视口几何重构与跨模块不变量 Spec 门禁
Outcome: PASS (Round 2；Round 1 CHANGES_REQUIRED 已闭环)
Rounds: 2 / 3 / 6
Failed invocations: 0
Fallback / escalation: none
Budget extensions: none
Unresolved blockers: none
```
