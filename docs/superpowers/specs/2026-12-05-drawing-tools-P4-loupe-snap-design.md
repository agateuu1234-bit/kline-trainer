# 画线工具 P4：局部放大镜（Loupe）+ K 线高低点磁吸 + 网格量化 — 细分设计规格

- **阶段**：P4（Track A — iOS 画线工具）
- **状态**：已通过 L2 Spec Review（待用户确认拍板）
- **日期**：2026-12-05
- **分支**：`feat/drawing-p4-loupe-snap`（基于 `origin/main` `7e39d80c`）
- **流程级别**：`Workflow Routing V1.0.0` **W3 Full**（Spec + L2 Spec Review → 用户拍板 → Plan + L2 Plan Review → TDD 实施 → 全量门禁 + Pre-PR L2 Review）
- **契约与存储**：**零** SQLite Schema 迁移（维持 `PRAGMA user_version == 8`）、**零** `CONTRACT_VERSION` 变更（维持 `"1.17"`）、**不修改** `SettingsStore` / `SettingsPanel`（仅预留 P6 默认值注入构造参数）。

---

## §0 现状基线、已拍板决策与方案比选

### §0.1 现状代码与测试基线
1. **已有拖动与节点底座**：
   - `DrawingNodeDrag.swift`：已实现 D134d 屏幕 delta → 锚点增量线性公式 `anchorDelta(translation:mapper:)`（全程不经 `priceToY`/`yToPrice` 往返，保持 `translation == .zero` / `translation.y == 0` 逐位零漂移幂等性，并将 `translation.x` 按 `(translation.x / step).rounded(.toNearestOrAwayFromZero)` 量化为整数 K 线索引增量），以及 D137 `producesRealNode` / `textTailProducesReal` 后置条件、`clampIndex` / `clampPrice` / `clampTextTail` 限幅、6 种 `NodeDragMode`（`.singleAnchor`、`.cycleSpacing`、`.translateAll`、`.timeRulerHorizontal`、`.textTail`、`.textTranslate`）与 `computePayload(...)`。
   - `DrawingNodeGeometry.swift`：`toolsWithNodes`（9 种：`horizontal`、`trend`、`channel`、`polyline`、`golden`、`wave`、`timeRuler`、`rect`、`text` 的尾巴节点 index 0）、`toolsWithoutNodes`（`cycle`、`fib`）。
   - `CycleLineTool.swift:39-40`：`triggersLoupeOnDrag = true`；`FibonacciTimeTool.swift:33-34`：`triggersLoupeOnDrag = false`；`TextTool.swift:46-47`：`triggersLoupeOnDrag = false`（仅本体 `.textTranslate` 不触发；尾巴节点 `.textTail` 按节点拖动语义单独处理）。
   - `DrawingSession.swift`：持有 `nodeDragOwner`、`@ObservationIgnored nodeDragPayload`、`@ObservationIgnored nodeDragTranslationX`、`beginNodeDrag` / `endNodeDrag`、`public init() {}`；`DrawingSessionSourceGuardTests` 禁止 `DrawingSession` 出现 `\n    public func `，`NodeDragSourceGuardTests` G13/G15 约束 `endNodeDrag()` 与 `nodeDragOwner = ` 在 `DrawingSession.swift` 中各精确出现 2 次，G14 约束 `DrawingEditRouter` 写方法（10 个）与 `Enabled` 谓词（5 个）呈精确集合等式，且两者**源码函数体内均须字面包含 `nodeDragInFlight(`**。
   - `TrainingEngine.restoreDrawingSessionAfterPeriodChange`（`TrainingEngine.swift`）已统一在切周期时清理 pending 锚点、结束 `nodeDrag` 并清空选中。
2. **已有面板与 UI 结构**：
   - `Models.swift:55-57`：`PanelId` 为 `.upper` / `.lower` 两面板，各自渲染完整 `KLineRenderState`（含 `frames: ChartPanelFrames`、`viewport: ChartViewport`、`visibleCandles: ArraySlice<KLineCandle>`，其中 `KLineCandle` 已自带预计算 `.ma66` / `.bollUpper` / `.bollMid` / `.bollLower`；`RenderStateBuilder.make` 已对末根进行中聚合 K 线合成 reveal 安全的 `partial` slice，且 `slice.startIndex == viewport.startIndex`，绝不泄露未来 bar）。`PriceRange` 暴露 `min` / `max`（无 `.span`/`.mid`）。
   - `DrawingModeBar.swift:40-44`：底栏 🔒 按钮当前直接绑定 `Button(action: onToggleLock)` 与 `.disabled(!lockEnabled)`；该文件仅在 `showsTradeButtons`（训练 / 复盘回放交易栏）分支挂载。
   - `TrainingView.swift`：`ChartPanelsContainer` 渲染上下两块 `ChartContainerView` 并在 `.accessibilityIdentifier("chartPanels")` 之前承载 `DrawingStylePanel`（`DrawingStylePanelSourceGuardTests.callSiteMeasuresBeforePadding` 对 `DrawingStylePanel(session:` 到 `.accessibilityIdentifier("chartPanels")` 做精确源码切片校验；`lifecycleOnChangeHandlersUseFailClosedPendingNotClear` 对 `drawingModeActive` 到 `engine.tick.globalTickIndex` 的 `.onChange` 链做源码切片校验；`TrainingViewShellSourceGuardTests.drawingModeOnChangeStaysUnconditional` 禁止 `drawingModeActive` 的 `.onChange` 出现 `if `）。
3. **当前仓测试基线**（来自 `origin/main` `7e39d80c` 记录）：Mac Catalyst 既有基线为 `2337` tests / `142` 已知失败（P4 不得新增非预期失败；若新增 Catalyst UI/render 测试，须同步检查 `.github/scripts/uikit-expected-tests.py`）。

### §0.2 用户已拍板的核心交互与几何决策
1. **放大镜倍率、网格步进与磁吸标签**：
   - 放大倍率固定 **`2.2x`**；
   - 水平网格量化步进固定 **1 根 K 线中心**（直接复用 `DrawingNodeDrag.anchorDelta` 既有整数索引步进，不重复造轮子）；
   - 垂直网格量化步进采用**屏幕等距 `5pt`**（先量化 `translation.y` 再送入 `anchorDelta` 线性公式，绝不经 `priceToY`/`yToPrice` 往返反算，确保 `|translation.y| < 2.5pt` 死区及 `translation.y == 0` 保持逐位零价位漂移）；
   - 磁吸命中徽章文案为 `吸附 H <price>` / `吸附 L <price>`（价格格式 `"%.2f"`，与 `DrawingLabelLayout` 一致）。
2. **K 线磁吸目标与无节点/斐波那契边界**：
   - 磁吸目标**仅限当前可见且已揭示 K 线的 `high` 与 `low`**（不含 `open`/`close`）；
   - 命中判定采用**无状态 2D 屏幕欧氏距离 `<= 12pt`**（落入即吸，离开即顺滑脱吸，无滞回粘滞）；
   - **纯横拖 D134d 守恒边界**：当 `translation.y == 0`（纯水平位移）时，**不触发高/低点价位磁吸**，严格守住 `baseAnchor.price` 逐位不变（避免靠近 K 线 H/L 时水平轻移意外发生垂直跳价并破坏门 ⑥ 幂等与不脏写不变量）；只要 `translation.y != 0` 且处于支持磁吸的节点模式即可触发磁吸；
   - **周期线（`cycle`）**：无论 `.cycleSpacing` 还是 `.translateAll` 均触发放大镜，**仅做水平 1 根 K 线网格量化**，不做高/低点价位磁吸、不显示磁吸徽章；
   - **斐波那契（`fib`）**：**不触发**放大镜、不做磁吸（遵循 `FibonacciTimeTool.triggersLoupeOnDrag == false`）。
3. **底栏「锁定（🔒）」长按切换「吸附」开关与复盘 D19 边界**：
   - 训练/回放画线模式下（`showsTradeButtons` 作用域，`DrawingBottomBar` 挂载），只要 `!nodeDragInFlight`，**随时可长按 🔒 弹出「吸附」小滑块开关**（即使当前未选中任何画线、🔒 短按处于禁用态时，长按同样可用，并抑制长按松手误触发短按）；
   - 短按 🔒 仍严格受 `lockEnabled`（`DrawingEditRouter.lockButtonEnabled(engine:)`）门控，且禁用态保留清晰的暗化视觉样式；
   - **复盘模式边界（D19）**：复盘模式专属 6 键底栏留给 P5；当前在复盘模式受 `editableIgnoringGeometry`（`guard engine.flow.mode != .review`）门控已禁止选中与拖动节点，且 `DrawingBottomBar` 不在复盘分支挂载，因此本阶段复盘模式既不暴露「吸附」UI 开关也不触发拖动放大镜；未来 P5 开放复盘交互后，将直接消费 `DrawingSession.snapEnabled`（默认 `true`，P6 由 `SettingsStore` 注入）。
4. **文字标注（`.text`）拖动触发边界**：
   - 仅**尾巴尖节点**（`NodeDragMode.textTail`，node index 0）拖动触发放大镜、5pt 垂直/1-candle 水平网格量化与高低点磁吸；
   - 文字气泡本体平移（`NodeDragMode.textTranslate`）**不触发**放大镜、不做网格覆盖也不做磁吸，保持 P3 既有刚体平移体验。

### §0.3 方案比选与取舍结论
| 维度 | 方案 A（采纳） | 方案 B（否决） | 理由 |
|---|---|---|---|
| **拖动量化与磁吸计算位置** | 保留 `DrawingNodeDrag.computePayload` 连续数学函数不变，新增平台无关纯函数模块 `DrawingDragSnap.swift` + `DrawingNodeDrag.resolvePayload(...)` 先量化位移再复用 `anchorDelta` 并叠加无状态 H/L 磁吸 | 直接改写 `DrawingNodeDrag.computePayload` 内部实现，或使用 `yToPrice(priceToY)` 往返反算 | `DrawingNodeDragGeometryTests` 直接测 D134d 连续步进与零增量幂等；先量化 `translation.y` 再送 `anchorDelta` 可彻底消除 `yToPrice` 往返漂移并保持纯横拖逐位零误差 |
| **放大镜跨面板承载方式** | 几何与视口计算在 `DrawingLoupeGeometry.swift` 纯函数化；视图层作为 `DrawingLoupeHostView`（UIKit `UIView` + `UIViewRepresentable`）挂载在 `ChartPanelsContainer` 外层（在 `.accessibilityIdentifier("chartPanels")` 之后） | 让上/下面板的 `KLineView` 取消 `clipsToBounds` 互相跨出绘制，或在 SwiftUI `Canvas` 中每帧绑定 `@Observable` 重绘 | 取消 `clipsToBounds` 会与父容器层级、圆角投影及命中穿透耦合；每帧 `@Observable` 会驱动 `TrainingView` SwiftUI body 60fps 抖动。专用 `loupeObserver` + UIKit `setNeedsDisplay()` 可实现 60fps 零 SwiftUI 重排且不干扰 `DrawingStylePanelSourceGuardTests` 切片 |
| **局内吸附状态持有与 P6 预留** | 状态归 `DrawingSession`（`snapEnabled: Bool`，`public init(snapEnabled: Bool = true)`，`internal setSnapEnabled(_:)` 经 `DrawingEditRouter` 读写） | 挂在 `TrainingView` `@State` 或提前改动 `SettingsStore` | `DrawingEditRouter` / `ChartContainerView` 直接消费，无需通过视图参数层层透传；`init(snapEnabled:)` 为 P6 提供零破坏注入点，本阶段零改动 `Settings*` |

---

## §1 详细设计（D192 – D196）

### D192：网格量化与 K 线高低点无状态磁吸（纯函数底座 `DrawingDragSnap.swift` + `DrawingNodeDrag.swift`）

#### 1. 核心数据结构与常量（`ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingDragSnap.swift`，需 `import Foundation`）
```swift
import Foundation

public enum DrawingSnapKind: String, Equatable, Sendable {
    case high
    case low
}

public struct DrawingSnapMatch: Equatable, Sendable {
    public let candleIndex: Int
    public let kind: DrawingSnapKind
    public let price: Double

    public var badgeText: String {
        let tag = (kind == .high) ? "H" : "L"
        return String(format: "吸附 %@ %.2f", tag, price)
    }
}

public enum DrawingDragSnap {
    public static let snapRadiusPt: CGFloat = 12.0
    public static let verticalGridStepPt: CGFloat = 5.0
    public static let loupeMagnification: CGFloat = 2.2
}
```

#### 2. 垂直 `5pt` 量化与 `anchorDelta` 复用（零往返漂移）
- 纯函数 `DrawingDragSnap.quantizeVerticalTranslation(_ dy: CGFloat, stepPt: CGFloat = verticalGridStepPt) -> CGFloat`：
  - 若 `!dy.isFinite || dy == 0` → 返回 `0`；
  - 若 `!stepPt.isFinite || stepPt <= 0` → 返回 `dy`；
  - 否则返回 `(dy / stepPt).rounded(.toNearestOrAwayFromZero) * stepPt`。
- **关键几何性质（解决往返漂移）**：
  - 将 `(translation.x, quantizeVerticalTranslation(translation.y))` 直接传入现有 `DrawingNodeDrag.anchorDelta(translation:mapper:)`：
    - `translation.x` 沿用既有 `(translation.x / step).rounded(.toNearestOrAwayFromZero)`，不重复实现横向取整；
    - 当 `|translation.y| < 2.5pt`（包括 `translation.y == 0`）时，`quantizedY == 0` → `anchorDelta.price == -0.0 * span / height == 0` → `base.price + 0 == base.price` **逐位不动**，彻底消除半格死区内微小抖动与 `priceToY`/`yToPrice` 往返偏差；
    - 当 `|translation.y| >= 2.5pt` 时，每跨越 `5pt` 屏幕距离精确增减等距价格增量 `±5.0 * span / height`。

#### 3. K 线高低点磁吸纯函数 `nearestHighLowSnap(...)`
- **输入**：`targetPoint: CGPoint`（主图屏幕落点，即 `CGPoint(x: anchorStartScreenPoint.x + translation.x, y: anchorStartScreenPoint.y + translation.y)`，注意使用未取整的瞬时手势落点以便用户靠近真实 K 线高低点 `12pt` 内即平滑吸附）、`visibleCandles: ArraySlice<KLineCandle>`、`startIndex: Int`（传入 `viewport.startIndex`，内部用 `for (offset, candle) in visibleCandles.enumerated()` 计算 `candleIndex = startIndex + offset`，免疫合成测试切片 `startIndex == 0` 偏移）、`mapper: CoordinateMapper`、`thresholdPt: CGFloat = snapRadiusPt`。
- **Reveal 安全**：`visibleCandles` 来自 `RenderStateBuilder.make` 的 reveal-safe 切片（已含末根 `partial` 聚合 K 线），绝不读取未揭示未来 K 线。
- **防御式边界**：
  - 若 `!targetPoint.x.isFinite || !targetPoint.y.isFinite`、`!thresholdPt.isFinite || thresholdPt <= 0`、`visibleCandles.isEmpty` 或 `mapper.chartRect.width <= 0 || mapper.chartRect.height <= 0`，直接返回 `nil`。
  - 对每根可见 K 线，跳过 `high` / `low` 非有限值候选点；分别计算 `(candleX, mapper.priceToY(candle.high))` 与 `(candleX, mapper.priceToY(candle.low))` 到 `targetPoint` 的 2D 屏幕欧氏距离 `hypot(dx, dy)`。
- **命中与确定性破平局**：
  - 仅保留有限且 `distance <= thresholdPt` 的候选；
  - 先按精确浮点 `<` 选最小 `distance`；若 `distance` 严格相等（`==`），按 **`candleIndex` 升序**优先，若仍相同则 **`.high` 优于 `.low`**，完全确定性、无阈值滞回锁死。

#### 4. 全模式统一路由与 D134d / D137 守恒解析 `DrawingNodeDrag.resolvePayload(...)`
按真实 `DrawingSession.NodeDragMode`（`DrawingSession.swift:205-212`）与 `DrawingToolType` 精确矩阵执行（`translation == .zero` 统一直接透传原锚点、零偏移、无磁吸）：

| `NodeDragMode` | 工具细分 | 水平步进 | 垂直 `5pt` 步进 | K 线 H/L 磁吸（仅当 `snapEnabled && translation.y != 0`） | 触发放大镜 & 焦点 `(focalIndex, focalPrice)` |
|---|---|---|---|---|---|
| `.singleAnchor` | `.horizontal`（`DrawingAnchor` 含 `candleIndex`，其中 `.ray` 子型消耗 `candleIndex` 起止点，`.straight` 仅消耗 `price`） | 沿用既有 `anchorDelta.index` 经 `clampIndex` 夹紧（保持水平射线起始点横向拖动） | `quantizeVerticalTranslation` → `anchorDelta` | 命中时**仅替换 `anchor.price = match.price`**（不改横向索引或逻辑语义），需通过 `clampPrice` + D137 `producesRealNode`；未通过则 fail-closed 回退量化值且 `snapMatch = nil` | **触发**；`focalIndex = Double(mapper.nearestIndex(forX: candidatePoint.x))`（紧随手指水平落点所在 K 线），`focalPrice = resolvedAnchor.price` |
| `.singleAnchor` | 其余 6 个有节点单点拖动工具（`.trend`、`.channel`、`.rect`、`.polyline`、`.golden`、`.wave`） | `anchorDelta.index`（1 根 K 线） | `quantizeVerticalTranslation` → `anchorDelta` | 命中时替换 `candleIndex = match.candleIndex` 与 `price = match.price`；需通过 `clampIndex` + `clampPrice` + D137 `producesRealNode`；未通过则 fail-closed 回退量化值且 `snapMatch = nil` | **触发**；`focalIndex = Double(resolvedAnchor.candleIndex)`，`focalPrice = resolvedAnchor.price` |
| `.timeRulerHorizontal` | `.timeRuler`（水平测距双端点，共享 `syncedPrice`） | `anchorDelta.index`（1 根 K 线，严禁与另一端 `otherOld.candleIndex` 重合） | `quantizeVerticalTranslation` → `anchorDelta` 同步更新 `syncedPrice` | 命中时将拖动端设为 `match.candleIndex`（**不得等于 `otherOld.candleIndex`**，若重合或 `visibleIndexBounds` 越界则按原逻辑让位或 fail-closed 回退量化坐标并置 `snapMatch = nil`），双端 `price` 同步为夹紧后 `match.price`；需满足 `tool.isVisible(drawing:mapper:)` 与非退化不重合保护 | **触发**；`focalIndex = Double(resolvedMovedAnchor.candleIndex)`，`focalPrice = resolvedMovedAnchor.price`（**紧跟被拖端点与同步价位，不取视口中点**） |
| `.textTail` | `.text` 尾巴尖（node index 0） | `anchorDelta.index`（1 根 K 线） | `quantizeVerticalTranslation` → `anchorDelta` | 命中时替换尾巴 `candleIndex = match.candleIndex` 与 `price = match.price`；必须满足 `DrawingNodeDrag.textTailProducesReal` + `clampTextTail`；不满足则 fail-closed 回退量化结果且 `snapMatch = nil` | **触发**；`focalIndex = Double(resolvedTail.candleIndex)`，`focalPrice = resolvedTail.price` |
| `.textTranslate` | `.text` 气泡本体平移 | 维持 P3 原 `computePayload` | 维持 P3 原 `computePayload` | **不磁吸**（`snapMatch = nil`） | **不触发**（`loupeFocus = nil`） |
| `.cycleSpacing` / `.translateAll` | `.cycle`（`CycleLineTool.triggersLoupeOnDrag == true`） | 复用 `anchorDelta(translation:mapper:)?.index` 做整数 K 线增量量化 | 不适用（周期线为全高竖线） | **不磁吸**（`snapMatch = nil`） | **触发**；`focalIndex = Double(quantizedCycleFocusIndex)`，`focalPrice = (priceRange.min + priceRange.max) * 0.5`（仅无纵坐标的纯竖线取视口价位中心） |
| `.cycleSpacing` / `.translateAll` | `.fib`（`FibonacciTimeTool.triggersLoupeOnDrag == false`） | 维持既有 `computePayload` | 不适用 | **不磁吸**（`snapMatch = nil`） | **不触发**（`loupeFocus = nil`） |

- **接口契约补全**：
  ```swift
  public struct DrawingLoupeFocus: Equatable, Sendable {
      public let focalCandleIndex: Double
      public let focalPrice: Double
      public let draggingNodeIndex: Int?
      public let showCycleVerticalGuide: Bool
  }

  public struct ResolvedNodeDrag: Equatable, Sendable {
      public let payload: DrawingSession.NodeDragPayload
      public let snapMatch: DrawingSnapMatch?
      public let quantizedCandleDelta: Int?
      public let loupeFocus: DrawingLoupeFocus?
  }

  static func resolvePayload(
      drawing: DrawingObject,
      owner: DrawingSession.NodeDragOwner,
      translation: CGPoint,
      mapper: CoordinateMapper,
      tool: any DrawingTool,
      visibleCandles: ArraySlice<KLineCandle>,
      startIndex: Int,
      snapEnabled: Bool
  ) -> ResolvedNodeDrag?
  ```
> 注：`ChartContainerView.handleNodeDrag` 对非触发工具（`.fib`、`.textTranslate`）收到 `loupeFocus == nil` 时立即清零 `activeLoupeState`；对于 `.cycle`，主画布仍沿用 `nodeDragTranslationX` 维持既有 `NodeDragCandidateTests.nodelessDragUpdatesSmoothPreviewAndSnapsOnEnd` 平滑预览与松手整数归整，同时将 `quantizedCandleDelta` 写入 `session.setNodeDragQuantizedCandleDelta(_:)`（放大镜内周期线按量化后索引绘制并居中，松手时同步整数落格）。

---

### D193：`DrawingSession` 吸附开关与放大镜瞬态状态（预留 P6 注入点）

1. **属性与构造器（`DrawingSession.swift`）**：
   - `public private(set) var snapEnabled: Bool`（`@Observable` 追踪，供底栏与弹出滑块实时响应）；
   - `@ObservationIgnored public private(set) var nodeDragQuantizedCandleDelta: Int?`（仅 `.cycle` 拖动期间保存量化 K 线增量）；
   - `@ObservationIgnored public private(set) var activeLoupeState: DrawingLoupeState?`（避免拖动期间每帧触发 `TrainingView` SwiftUI body 刷新）；
   - `@ObservationIgnored internal var loupeObserverToken: UUID?` 与 `@ObservationIgnored internal var loupeObserver: ((DrawingLoupeState?) -> Void)?`（支持 `DrawingLoupeHostView.Coordinator` 注册/注销唯一 observer，面板重建时不互相覆盖错清）。
   - 构造器兼容零参调用并预留 P6 注入：
     ```swift
     public init(snapEnabled: Bool = true) {
         self.snapEnabled = snapEnabled
     }
     ```
2. **内部 Mutator（严格遵守 `DrawingSessionSourceGuardTests` 禁止 `public func` 规则）**：
   - `func setSnapEnabled(_ enabled: Bool)`
   - `func setNodeDragQuantizedCandleDelta(_ delta: Int?)`
   - `func setActiveLoupeState(_ state: DrawingLoupeState?)`（写 `activeLoupeState` 并回调 `loupeObserver?(state)`）
   - `func setLoupeObserver(token: UUID, _ observer: ((DrawingLoupeState?) -> Void)?)` / `func clearLoupeObserver(token: UUID)`（仅当 `token == loupeObserverToken` 时清空，防止旧 `UIView` dismantle 误清掉新挂载视图的监听）
3. **单点无残留清理（G13 / G15 兼容）**：
   - 在现有 `endNodeDrag()` 内部清零流程中统一置空 `nodeDragQuantizedCandleDelta = nil` 并调用 `setActiveLoupeState(nil)`（保持 `DrawingSession.swift` 内 `endNodeDrag()` 调用次数仍严格等于 2、`nodeDragOwner = ` 赋值次数仍严格等于 2，完全不破坏 G13/G15！）。
   - 松手、`.cancelled` / `.failed`、多指冲突打断（arbiter `.ended`）、退出画线（`deactivate()` → `clearSelection()` → `endNodeDrag()`）及切周期 `TrainingEngine.restoreDrawingSessionAfterPeriodChange()` 均走 `endNodeDrag()`；另外在 `discardPendingAnchors()`（与 `deactivate()` 防御兜底）内显式执行 `nodeDragQuantizedCandleDelta = nil` 与 `setActiveLoupeState(nil)`，保证放大镜在任何退出/中断路径下均**同步归零、绝不残留**。
4. **`DrawingEditRouter` 门控与路由（遵守 G14 精确集合等式与函数体字面量守卫）**：
   - 新增 `static func snapToggleEnabled(engine: TrainingEngine) -> Bool`：
     ```swift
     !nodeDragInFlight(engine: engine) && engine.drawingSession.drawingModeActive
     ```
     （画线激活且非拖动中即随时可切，**不受 `selectedDrawingID` 或 `lockButtonEnabled` 限制**。）
   - 新增 `@discardableResult static func setSnapEnabled(_ enabled: Bool, engine: TrainingEngine) -> Bool`：
     ```swift
     guard !nodeDragInFlight(engine: engine),
           engine.drawingSession.drawingModeActive else { return false }
     engine.drawingSession.setSnapEnabled(enabled)
     return true
     ```
     （函数体内部显式包含 `nodeDragInFlight(` 字面量，完全满足 `NodeDragSourceGuardTests.swift:364` 循环断言。）
   - `DrawingEditRouter` 门控与 G14 对称守卫更新：`setSnapEnabled`（因函数名以 `Enabled` 结尾且体内含 `session.setSnapEnabled(`，同时进入 `writes` 与 `enabled` 集合）与 `snapToggleEnabled` 均在函数体显式包含 `nodeDragInFlight(`；`writes` 10→11、`enabled` 5→7。

---

### D194：局部放大镜几何映射与对面板渲染（`DrawingLoupeGeometry.swift` + `DrawingLoupeView.swift` + `ChartPanelsContainer`）

#### 1. 对面板定位几何（`DrawingLoupeGeometry.swift`）
- **对面板位置**：
  - 在**上面板（`PanelId.upper`）**拖动 → 放大镜**贴底**占据**下面板（`PanelId.lower`）下半部**；
  - 在**下面板（`PanelId.lower`）**拖动 → 放大镜**贴顶**占据**上面板（`PanelId.upper`）上半部**；
- **尺寸计算函数 `DrawingLoupeLayout.loupeFrame(sourcePanel:upperMainWidth:upperFrame:lowerFrame:)`**：
  - 水平边界：对齐目标面板 K 线显示区宽带（`ChartPanelFrames.split(in:).mainChart` 在本仓内等同于面板全宽，`ChartPanelFrames.mainChart` 左右再各内缩 `horizontalInset = 6pt` 对齐 mockup `left:6px; right:6px`，宽度 = `targetPanelFrame.width - 12`）；
  - 垂直边界（严格对齐 HTML mockup `left:6px; right:6px; top:50%; bottom:3px` 与上置 `top:16px`，全部显式常量 `horizontalInset = 6`、`topInset = 16`、`bottomInset = 3`）：
    - `sourcePanel == .upper`（目标为 `lowerFrame`）：
      `loupeHeight = floor(lowerFrame.height * 0.5) - bottomInset`，
      `rect = CGRect(x: lowerFrame.minX + 6, y: lowerFrame.maxY - bottomInset - loupeHeight, width: lowerFrame.width - 12, height: loupeHeight)`（贴底半高，与 mockup `top:50%; bottom:3px` 一致）；
    - `sourcePanel == .lower`（目标为 `upperFrame`）：
      `loupeHeight = floor(upperFrame.height * 0.5) - topInset`，
      `rect = CGRect(x: upperFrame.minX + 6, y: upperFrame.minY + topInset, width: upperFrame.width - 12, height: loupeHeight)`（贴顶半高，与 mockup `top:16px; bottom:50%` 一致）；
  - **Fail-closed**：若 `upperFrame` / `lowerFrame` 宽高 `<= 12` 或任意坐标非有限，返回 `.zero`。

#### 2. `2.2x` 放大视口居中与 `PriceRange` 构造（`DrawingLoupeLayout.zoomedMapper(...)`）
- **放大倍率**：固定 `DrawingDragSnap.loupeMagnification = 2.2`。
- **视口中心严格对齐 `(focalCandleIndex, focalPrice)`**：
  - 水平方向：在放大镜内部矩形 `loupeBounds`（本地坐标 `(0, 0, w, h)`）中，令 `stepX = sourceMapper.viewport.geometry.candleStep * 2.2`；通过计算连续偏移将 `focalCandleIndex` 精确映射至 `loupeBounds.midX`：
    - 构造局部 `ChartViewport` 与 `CoordinateMapper`，使得 `loupeMapper.indexToX(focalCandleIndex)` 与 `loupeBounds.midX` 偏差 `<= 1pt`（在像素取整误差内严格居中）；
    - 仅渲染落入 `[startIndex, startIndex + visibleCandles.count - 1]` 范围内且处于放大视窗的已揭示 K 线。
  - 垂直方向（使用 `PriceRange.min` / `PriceRange.max`）：
    - `sourceSpan = sourcePriceRange.max - sourcePriceRange.min`（若 `<= 0` 或非有限则 fail-closed 返回 `nil`）；
    - `zoomedSpan = sourceSpan / 2.2`；
    - 构造放大镜值域 `PriceRange(min: focalPrice - zoomedSpan * 0.5, max: focalPrice + zoomedSpan * 0.5)`，确保 `loupeMapper.priceToY(focalPrice)` 精确落在 `loupeBounds.midY`（对于无纵坐标的 `.cycle` 竖线，`focalPrice = (sourcePriceRange.min + sourcePriceRange.max) * 0.5`）。
- **网格辅助线**：放大镜画布内绘制细虚线/低透明度网格（水平按每根 K 线中心对齐、垂直按 `5pt * 2.2 = 11pt` 等距对齐），颜色随 `AppPalette`（`dark` / `light`）自适应。

#### 3. 放大镜内容合成、z-order 与性能优化（`m05` 60fps 预算）
- `DrawingLoupeState`（不可变 `Equatable`、`Sendable` 快照）：
  - `sourcePanel: PanelId`
  - `scheme: AppColorScheme`
  - `magnification: CGFloat`（`2.2`）
  - `sourceViewport: ChartViewport`
  - `visibleCandles: ArraySlice<KLineCandle>`（直接复用 `KLineRenderState.visibleCandles`，已自带 `.ma66` / `.boll*` 且保持 reveal 安全，**不额外拷贝全数组**）
  - `drawings: [DrawingObject]`（同周期可见画线；若拖动中，用当前拖动预览状态替换被拖画线；若 `.cycle` 则按量化索引生成预览线）
  - `draggingDrawingID: DrawingID`
  - `draggingNodeIndex: Int?`（周期线为 `nil`，其余为被拖节点下标）
  - `focalCandleIndex: Double`
  - `focalPrice: Double`
  - `snapMatch: DrawingSnapMatch?`
  - `showCycleVerticalGuide: Bool`（`.cycle` 时绘制贯通竖直焦点参考线）
- **绘制管线（`DrawingLoupeView: UIView` CoreGraphics `draw(_:)`）**：
  - 裁剪至圆角内容区域（`cornerRadius = 12`，`1.5pt` 边框与阴影）；
  - 仅复用主图绘制能力（K 线实体与影线、MA66/BOLL 若存在、同周期其它画线、当前拖动预览线、高亮被拖节点与磁吸十字/高亮环），绝不混入副图成交量/MACD；
  - 左上角 `局部放大` 胶囊 + 右上角（仅 `snapMatch != nil`）`吸附 H/L %.2f` 胶囊，颜色严格走 `AppPalette.forScheme(scheme)`；
  - `isUserInteractionEnabled = false` / `.allowsHitTesting(false)`（零手势拦截）。
- **z-order 与 hosted 测试安全**：
  - 在 `ChartPanelsContainer`（`TrainingView.swift`）中，`.overlay` 挂载在 `.accessibilityIdentifier("chartPanels")` **之后**，z-order 位于 `DrawingStylePanel` 之上（拖动期间样式控件本就因 `D135d` 禁灰，放大镜绝不被半遮挡）；
  - 当 `activeLoupeState == nil` 时 `DrawingLoupeHostView` 保持 `isHidden = true` / 空绘制，保证复用 `ChartPanelsContainer` 的全部 hosted 布局不变量测试行为完全不变。

---

### D195：底栏 🔒 长按弹出「吸附」开关（`DrawingModeBar.swift` + `DrawingSnapPopover.swift` + `TrainingView.swift`）

1. **短按与长按消歧（`DrawingModeBar.swift`）**：
   - `DrawingBottomBar` 内部**严格保持 5 个 `Button`**（`DrawingInteractionUISourceGuardTests.bottomBarHasExactlyFiveKeys` 统计 `"Button"` 子串计数仍为 5）。
   - `DrawingBottomBar` 新增参数（带安全默认值）：
     - `snapToggleEnabled: Bool = false`
     - `onLongPressLock: () -> Void = {}`
   - 锁定键（🔒）交互改造：
     - 使用 `@State private var suppressNextLockTap = false` 防止长按松手瞬间触发短按；
     - **短按**：`Button { if suppressNextLockTap { suppressNextLockTap = false; return }; guard lockEnabled else { return }; onToggleLock() } label: { ... }`；
     - **视觉禁用态**：显式绑定 `.foregroundStyle(lockEnabled ? .primary : .secondary)` / 禁用态透明度，保留与原 `.disabled(!lockEnabled)` 一致的灰态；
     - **长按**：`.simultaneousGesture(LongPressGesture(minimumDuration: 0.4).onEnded { _ in guard snapToggleEnabled else { return }; suppressNextLockTap = true; onLongPressLock() })`（使用 `simultaneousGesture` 确保短按拍击在手指抬起时零延迟立即响应）；
     - 整体手势禁灰条件：`.disabled(!lockEnabled && !snapToggleEnabled)`；
     - 保留 `.accessibilityLabel(lockIsOn ? "解锁" : "锁定")`。
2. **「吸附」紧凑滑块弹出层（`DrawingSnapPopover.swift` + `TrainingView.swift`）**：
   - **独立文件 `DrawingSnapPopover.swift`**：避免向 `DrawingModeBar.swift` 切片引入多余 `"Button"` 字面量；包含：
     - 透明点按空白收起层（使用 `Color.clear.contentShape(Rectangle()).onTapGesture { onDismiss() }`，位于浮层之下、图表面板与空白区域之上，点空白处即刻收起）；
     - 贴近底栏 🔒 按钮正上方的圆角浮层卡片：左侧 `"吸附"` 文案 + 右侧紧凑绿色滑块开关（`Toggle("", isOn: Binding(...))` + `.tint(Color(red: 0x34/255, green: 0xC7/255, blue: 0x59/255))` `#34C759`，颜色经 `AppPalette` 适配明暗主题）。
   - **自动收起状态联动（`TrainingView.swift`）**：
     - `@State private var snapMenuPresented = false`；
     - 长按 🔒（且 `snapToggleEnabled` 为真）时设置 `snapMenuPresented = true`；
     - 当 `engine.drawingSession.drawingModeActive` 变为 `false`（可直接在现有 `drawingModeActive` `.onChange` 末尾追加无条件 `snapMenuPresented = false`，绝不写 `if`，满足 `TrainingViewShellSourceGuardTests.drawingModeOnChangeStaysUnconditional`），或拖动开始 / `globalTickIndex` 变化时，新增 `.onChange` **统一置于 `.onChange(of: engine.tick.globalTickIndex)` 之后**，自动将 `snapMenuPresented = false`（满足 `DrawingStylePanelSourceGuardTests.lifecycleOnChangeHandlersUseFailClosedPendingNotClear` 切片完整）。

---

### D196：受影响的源码守卫测试与验证计划

#### 1. 源码守卫测试核查清单
| 守卫测试文件 & 用例 | 影响评估 | 处理方式 |
|---|---|---|
| `DrawingSessionSourceGuardTests.drawingSessionMutatorsAreNotPublic` | 禁止 `DrawingSession` 出现 `\n    public func ` | 新 mutator `setSnapEnabled` / `setNodeDragQuantizedCandleDelta` / `setActiveLoupeState` / `setLoupeObserver` / `clearLoupeObserver` 声明为 `internal`；`init(snapEnabled: Bool = true)` 为 `init` 非 `func` |
| `NodeDragSourceGuardTests` G13 & G15 | 校验 `DrawingSession.swift` 中 `endNodeDrag()` 与 `nodeDragOwner = ` 各恰有 2 处 | 清理逻辑统一放进现有 `endNodeDrag()` 中执行，不新增外部直接写 `nodeDragOwner` 或额外 `endNodeDrag()` 调用 |
| `NodeDragSourceGuardTests` G14 | 白名单核查 `DrawingEditRouter` 写方法（原 10）与 `Enabled` 谓词（原 5）集合等式，且每函数体字面包含 `nodeDragInFlight(` | `setSnapEnabled` 函数体内直接写 `nodeDragInFlight(`；更新 G14 `engineWriteAPILiterals` 增加 `"session.setSnapEnabled("`，`writes` 10→11（加 `setSnapEnabled`），`enabled` 5→7（加 `snapToggleEnabled` 与 `setSnapEnabled`，因 `enabledPredicateNames` 按后缀 `Enabled` 扫描） |
| `DrawingInteractionUISourceGuardTests.bottomBarHasExactlyFiveKeys` | 原断言 `DrawingModeBar.swift` 含 `.disabled(!lockEnabled)` 字面量且 `Button` 数恰为 5 | 弹出层与空白点击遮罩放进 `DrawingSnapPopover.swift` 保持 `DrawingBottomBar` `Button` 数 == 5；更新该守卫断言为验证“短按受 `lockEnabled` 门控 + 长按受 `snapToggleEnabled` 门控 + `.disabled(!lockEnabled && !snapToggleEnabled)`”，并新增 `trainingViewWiresSnapToRouter` |
| `DrawingStylePanelSourceGuardTests.callSiteMeasuresBeforePadding` | 切片范围从 `DrawingStylePanel(session:` 到 `.accessibilityIdentifier("chartPanels")` | 放大镜宿主与吸附弹出层均仅挂在 `.accessibilityIdentifier("chartPanels")` 之后（或底栏外层安全定位处），不侵入该切片 |
| `DrawingStylePanelSourceGuardTests.lifecycleOnChangeHandlersUseFailClosedPendingNotClear` | 切片范围从 `drawingModeActive` 到 `engine.tick.globalTickIndex` | 任何新增 `.onChange`（如 `nodeDragInFlight` / 周期变化关闭 `snapMenuPresented`）放在 `globalTickIndex` 之后 |
| `TrainingViewShellSourceGuardTests.drawingModeOnChangeStaysUnconditional` | 禁止 `drawingModeActive` 的 `.onChange` 出现 `if ` | `drawingModeActive` 变化回调内直接无条件写 `snapMenuPresented = false` |

#### 2. Host & Catalyst / iOS 测试矩阵
- **Host `swift test` 新增单元测试**：
  - `DrawingDragSnapTests`：
    1. H/L 磁吸命中（`<= 12pt` 取最近、精确等距 `(candleIndex 升序, .high 优于 .low)` 破平局、`badgeText == "吸附 H/L %.2f"`、`> 12pt` 脱吸、再次靠近再吸、不吸 `open`/`close`、非有限值与空蜡烛防崩溃、`partial` 末根 reveal 安全）；
    2. 网格量化（`quantizeVerticalTranslation` `5pt` 等距步进、`|dy| < 2.5pt` 与 `translation.y == 0` 精确零偏移 D134d、纯横拖 `translation.y == 0` 免疫 H/L 竖向跳价；`.horizontal` 模式在 `translation.y != 0` 靠近可见 K 线 H/L 时只吸价位，`.timeRulerHorizontal` 5pt 量化 + H/L 磁吸但拒与另一端重合，不满足 D137 `producesRealNode` / `textTailProducesReal` 时 fail-closed 回退）；
    3. 触发边界（9 种节点模式全部触发放大镜 + `.timeRulerHorizontal` 焦价跟着移动端点 `syncedPrice` + `.cycle` 水平 1 根量化但不磁吸 + `.fib` 不量化不触发 + `.textTail` 触发 + `.textTranslate` 不触发）；
    4. 锁定与路由门控（`locked == true` 拒拖、`DrawingEditRouter.snapToggleEnabled` 在无选中时为 `true`、拖动中为 `false`、`setSnapEnabled` 在拖动中拒改）。
  - `DrawingLoupeGeometryTests`：
    1. `.upper` 拖 → `.lower` 下半部、`sourcePanel == .lower` → `.upper` 上半部、`left+6 / right-6` 全宽与半面板高度、小尺寸 fail-closed 返回 `.zero`；
    2. `2.2x` 视口居中对齐（用 `PriceRange.min` / `PriceRange.max`，验证焦点映射到 `loupeBounds.midX`/`midY`）；
    3. `DrawingSession` 初始 `snapEnabled` 默认 `true`、`init(snapEnabled: false)` P6 注入生效、`loupeObserver` token 防旧视图错清；松手 / 取消 / `deactivate()` / `discardPendingAnchors()` / `restoreDrawingSessionAfterPeriodChange()` 后 `activeLoupeState == nil` 且 `nodeDragQuantizedCandleDelta == nil`；
    4. 共享 `ChartPanelsContainer` 在 `activeLoupeState == nil` 时保持宿主隐藏与布局零扰动。
  - 既有测试回归：`DrawingNodeDragGeometryTests`、`NodeDragRenderOverrideTests`、`NodeDragCandidateTests`、`DrawingUndoSourceGuardTests`。
- **端到端验证命令**：
  - `cd ios/Contracts && swift test`
  - Mac Catalyst `xcodebuild test` + `bash .github/scripts/catalyst-gate.sh` + `bash .github/scripts/catalyst-gate.test.sh`（若新增 UI/Catalyst 测试，核对 `.github/scripts/uikit-expected-tests.py`）
  - iOS Simulator `xcodebuild build`（`generic/platform=iOS Simulator`, `CODE_SIGNING_ALLOWED=NO`）
  - `./scripts/quality-check.sh --swift`（零新增复杂度/SwiftLint 债务）

---

## §2 并行隔离与禁止修改清单

本阶段严禁修改以下文件与目录：
- ⛔ Track D（战绩分析页）：`HomeView.swift`、`HomeAssetCardView.swift`、`HomeContent.swift`、`AppRootView.swift`、`AppRouter.swift`、`RecordRepository*`、`Analytics*`
- ⛔ Settings / Settlement / 网络配置：`Settings*`、`APIClient*`、`AppConfig.swift`、`AppContainer.swift`、`Settlement*`
- ⛔ QMT / CI：`backend/**`、`docs/runbooks/**`、`.github/workflows/**`
- ⛔ Schema / Contract：`CONTRACT_VERSION`、SQLite `user_version` 与迁移表

---

## §3 独立评审记录（L2 Spec Review）

| 轮次 | 评审层级 | 请求模型 | 实测模型（Provider / Model） | 工具调用统计 | 结论 | 关键发现与处置 |
|---|---|---|---|---|---|---|
| R1 | L2 | `opencode-go/glm-5.3` (`high`) | `opencode-go` / `glm-5.3` | 39 次（`grep: 22`, `read: 17`），0 错误 | `CHANGES_REQUIRED` | 1 Critical (`C1` 纯横拖与磁吸矛盾)、4 Major (`M1` `NodeDragMode` 枚举名误写、`M2` `yToPrice` 往返漂移、`M3` `timeRuler` 焦价错置与未量化、`M4` D19 复盘模式行为未界定)、14 Minor；已逐项在 D192–D196 中修复 |
| R2 | L2 | `opencode-go/glm-5.3` (`high`) | `opencode-go` / `glm-5.3` | 44 次（`grep: 20`, `read: 24`），0 错误 | **`PASS`** | 验证 R1 C1 / M1–M4 与 14 Minor 全数闭合；另提 7 项精确化 Minor（`.horizontal` 行明确沿用 `anchorDelta.index`、修正 `nearestIndex(forX:)` API 名与其余 6 个节点工具枚举名、修正 `discardPendingAnchors()` 清理描述、上置 `topInset = 16` 对齐 mockup、`.timeRulerHorizontal` 改为 `tool.isVisible` 门控、补充 `resolvePayload` 签名与复盘 `editableIgnoringGeometry` 真实边界），已全部顺手修订落稿 |
