# 画线工具 P4.1：OHLC 吸附可配 + 底栏画线设置弹窗与放大镜倍率实时预览 + 首页全局设置打通 + 放大镜顺滑度优化 — 增补设计规格

- **阶段**：P4.1（轨道 A — iOS 画线工具）
- **状态**：已批准（进入实施计划与 TDD 实施）
- **日期**：2026-12-05
- **分支**：`feat/drawing-p4-1-snap-loupe-settings`（基于 `origin/main` `822034a4`，已包含 #256 P4 与 #254 P6）
- **流程级别**：`Workflow Routing V1.0.0` **W3 Full**（方案对齐 → P4.1 增补 Spec + 独立 L2 Spec Review → 用户确认 → 实施 Plan + 独立 L2 Plan Review → TDD 实施 → 全量门禁 + Pre-PR L2 Review）
- **契约与存储**：**零** SQLite Schema 迁移（维持 `PRAGMA user_version == 8`）、**零** `CONTRACT_VERSION` 变更（维持 `"1.17"`）
- **权威前序**：
  - P4 Spec：`docs/superpowers/specs/2026-12-05-drawing-tools-P4-loupe-snap-design.md`（D192–D196）
  - P6 Spec：`docs/superpowers/specs/2026-12-05-drawing-p6-global-defaults-design.md`

---

## §0 现状基线、用户拍板决策（1A / 2A / 3A）与方案比选

### §0.1 现状代码基线
1. **吸附与放大镜（P4）**：
   - `DrawingDragSnap.swift`：当前仅支持 `DrawingSnapKind` 的 `.high`/`.low`；垂直位移经 `quantizeVerticalTranslation` 按 `5pt` 屏幕等距量子化；放大倍率固定 `loupeMagnification = 2.2`；磁吸函数 `nearestHighLowSnap(...)` 仅扫描 `high`/`low`。
   - `DrawingNodeDrag.swift`：`resolvePayload(...)` 将 `quantizeVerticalTranslation` 送入 `anchorDelta` 保持 D134d，各节点模式将 `focalCandleIndex` 固定为整数 `candleIndex`。在 `2.2x` 下 `5pt` 跳动即 `11pt`（在 `3.5x` 时将达 `17.5pt`），叠加水平跨 K 线整格切换导致放大镜画面跳格顿挫。
   - `DrawingLoupeGeometry.swift` 与 `DrawingLoupeView.swift`：`DrawingLoupeCanvasView` 已实现纯 CoreGraphics 的放大镜画布渲染，目前仅被 `DrawingLoupeHostView` 用于拖动时对面板覆盖层，尚未复用于设置预览。
   - `ChartContainerView.swift`：`rebuildRenderState` 在发布 `viewportMapper` 时已拿到真实、reveal-safe 的 `newState.viewport` 与 `newState.visibleCandles`，可零拷贝共享给局内设置弹窗实时预览。
2. **底栏与局内交互（P4）**：
   - `DrawingModeBar.swift`：5 键底栏，`🔒` 按钮混用了短按锁定与长按弹出 `DrawingSnapPopover`（带 `suppressNextLockTap` 消歧）。
   - `DrawingSnapPopover.swift`：仅承载单个「吸附」开关。
   - `TrainingView.swift`：`@State private var snapMenuPresented = false` 控制浮层，且已有受 `DrawingStylePanelSourceGuardTests` 与 `TrainingViewShellSourceGuardTests` 严格切片守卫的 `.onChange` 链。
3. **首页画线设置与持久化（P6）**：
   - `DrawingGlobalDefaults.swift`：已基于 `JSONSerialization` 实现 `version = 1` 容错编解码，当前仅含 `snapEnabled: Bool`、`geometricStyles` 与 `textStyle`。
   - `SettingsDAOImpl.swift`：通过 `settings` key-value 表 `keyDrawingGlobalDefaults = "drawing_global_defaults"` 存储，默认值为 `.default` 时自动 `DELETE`。
   - `DrawingSession.swift`：`seedGlobalDefaults(_:)` 在 `TrainingSessionCoordinator` 5 大入口注入全局默认，局内修改不回写 `SettingsStore`。
   - `SettingsDrawingDefaultsView.swift`：`ScrollView` 内含工具预览卡与工具默认参数卡；`dockedBottomBar` 下方叠放了 6+5 工具网格与单行「吸附」开关。

### §0.2 用户已拍板核心决策（1A / 2A / 3A）
| 维度 | 采纳方案 | 被否决备选 | 理由与取舍 |
|---|---|---|---|
| **1. 放大镜拖动丝滑度优化** | **1A**：垂直「微死区 `1.5pt` + 扣除死区后连续线性跟随」；水平「锚点按整数 `candleIndex` 落格（守 D137），非磁吸时放大镜视口中心 `focalCandleIndex` 按连续浮点位置平滑跟随，命中 OHLC 磁吸时视口中心与绿色锁环精准锁到目标点位」；背景横网格改柔和固定间距参考线 | **1B**（`1pt` 细步进 + 整格视口跳变） / **1C**（完全无死区） | 1B 在水平跨 K 线时仍有整格视口跳变；1C 在真机横拖时 `0.5pt` 手指微颤即改价触发磁吸，破坏纯横拖稳定性。1A 在严格守住 D134d 逐位零漂移与 D137 节点边界的前提下最大化丝滑跟手感 |
| **2. 首页 `SettingsDrawingDefaultsView` 排布** | **2A**：`ScrollView` 内新增独立「吸附与放大镜」全局设置卡片（位于工具参数卡下方，含总开关、OHLC 四价位独立开关、`1.5x~3.5x` 倍率滑块与数值、`114pt` `DrawingLoupePreviewView` 实时预览）；`dockedBottomBar` 移除原单行吸附条，仅保留 11 工具（6+5）网格 | **2B**（顶部分段 Tab 切换） / **2C**（底部单行弹出半屏 Sheet） | 2B 增加额外 Tab 切换；2C 折叠重要预览信息。2A 避免 390pt 竖屏下固定底栏过高挤压滚动区，进入页面即可直览全部全局配置 |
| **3. 4 个价位全关与总开关联动** | **3A**：状态解耦 + 禁灰保留 + 空勾选提示。总开关关闭时保留原 OHLC 勾选组合并将 4 个子开关置灰禁用；总开关开启但 4 个子开关全关时不自动跳关总开关，磁吸自然不命中任何价位，并在子开关下方展示一行小字提示 `"未勾选任何价位，当前不会触发吸附"` | **3B**（关最后一个子开关自动回弹关闭总开关、空态开总开关自动全选） | 3B 在用户想先全清再单选某一项价位时会出现突兀的总开关自动跳关。3A 保留用户意图的勾选记忆且状态完全自洽 |

---

## §1 详细设计（D197 – D202）

### D197：OHLC 四价位磁吸、优先级决胜与丝滑拖动纯函数底座（`DrawingDragSnap.swift` + `DrawingNodeDrag.swift`）

#### 1. `DrawingSnapKind`、`DrawingSnapTargets` 与 `DrawingDragSnap` 扩展（`DrawingDragSnap.swift`）
- **四价位枚举与固定优先级 `H > L > C > O`**：
  ```swift
  public enum DrawingSnapKind: String, CaseIterable, Equatable, Sendable {
      case high
      case low
      case open
      case close

      public var shortTag: String {
          switch self {
          case .high:  return "H"
          case .low:   return "L"
          case .open:  return "O"
          case .close: return "C"
          }
      }

      /// 同根 K 线等距破平局优先级：H > L > C > O
      public var tieBreakRank: Int {
          switch self {
          case .high:  return 0
          case .low:   return 1
          case .close: return 2
          case .open:  return 3
          }
      }
  }
  ```
- **`DrawingSnapMatch.badgeText`**：
  - `String(format: "吸附 %@ %.2f", kind.shortTag, price)`，对应生成 `"吸附 H %.2f"` / `"吸附 L %.2f"` / `"吸附 O %.2f"` / `"吸附 C %.2f"`。
- **OHLC 开关组合结构 `DrawingSnapTargets`**：
  ```swift
  public struct DrawingSnapTargets: Equatable, Sendable {
      public var high: Bool
      public var low: Bool
      public var open: Bool
      public var close: Bool

      public static let all = DrawingSnapTargets(high: true, low: true, open: true, close: true)
      public static let none = DrawingSnapTargets(high: false, low: false, open: false, close: false)

      public init(high: Bool = true, low: Bool = true, open: Bool = true, close: Bool = true) {
          self.high = high
          self.low = low
          self.open = open
          self.close = close
      }

      public var isEmpty: Bool { !high && !low && !open && !close }

      public func contains(_ kind: DrawingSnapKind) -> Bool {
          switch kind {
          case .high:  return high
          case .low:   return low
          case .open:  return open
          case .close: return close
          }
      }

      public mutating func set(_ kind: DrawingSnapKind, enabled: Bool) {
          switch kind {
          case .high:  high = enabled
          case .low:   low = enabled
          case .open:  open = enabled
          case .close: close = enabled
          }
      }

      /// 按 H/L/O/C 固定顺序输出紧凑标签（如 "HL"、"OC"），供设置列表摘要展示。
      public var compactTag: String {
          var s = ""
          if high { s += "H" }
          if low { s += "L" }
          if open { s += "O" }
          if close { s += "C" }
          return s
      }
  }
  ```
- **`DrawingDragSnap` 常量与倍率归一化**：
  - `public static let snapRadiusPt: CGFloat = 12.0`
  - `public static let verticalDeadZonePt: CGFloat = 1.5`
  - `public static let defaultLoupeMagnification: CGFloat = 2.2`
  - `public static let loupeMagnificationRange: ClosedRange<CGFloat> = 1.5...3.5`
  - `public static let loupeMagnificationStep: CGFloat = 0.1`
  - `public static let loupeMagnification: CGFloat = defaultLoupeMagnification`（兼容别名）
  - `public static func normalizedLoupeMagnification(_ value: CGFloat) -> CGFloat`：
    - 非有限值直接返回 `defaultLoupeMagnification`（`2.2`）；
    - 先夹取至 `loupeMagnificationRange`（`1.5...3.5`），再按 `0.1` 步进四舍五入：`(clamped * 10.0).rounded(.toNearestOrAwayFromZero) / 10.0`，再夹取至 `1.5...3.5`（避免浮点误差漂出闭区间）。

#### 2. 垂直丝滑跟随函数 `smoothedVerticalTranslation`（取代并删除 `5pt` `quantizeVerticalTranslation`）
- **明确删除旧符号**：删除 `DrawingDragSnap.verticalGridStepPt` 与 `DrawingDragSnap.quantizeVerticalTranslation(_:stepPt:)`，不在仓内保留两套垂直量化规则或兼容包装函数。
- `public static func smoothedVerticalTranslation(_ dy: CGFloat, deadZonePt: CGFloat = verticalDeadZonePt) -> CGFloat`：
  - 若 `!dy.isFinite || dy == 0` → 返回 `0`；
  - 若 `!deadZonePt.isFinite || deadZonePt <= 0` → 返回 `dy`；
  - 若 `abs(dy) <= deadZonePt` → 返回 `0`（微死区内保持逐位 `0`，守住横拖手抖不改价且不触发磁吸）；
  - 否则返回 `dy > 0 ? (dy - deadZonePt) : (dy + deadZonePt)`（越过死区从 `0` 连续线性起步，彻底消除 `5pt` → `11~17.5pt` 跳格顿挫）。
- **与 `DrawingNodeDrag.anchorDelta` 的 D134d 配合**：
  - 将 `(translation.x, smoothedVerticalTranslation(translation.y))` 传入既有 `DrawingNodeDrag.anchorDelta(translation:mapper:)`（全程不经 `priceToY`/`yToPrice` 往返反算）：
    - 当 `translation.y == 0` 或 `|translation.y| <= 1.5pt` 时，`effectiveY == 0` → `anchorDelta.price == -0.0 * span / height == 0` → `base.price + 0 == base.price` **逐位不动**；
    - 拖回原位（`translation == .zero`）逐位恒等不脏写。

#### 3. OHLC 无状态磁吸函数 `nearestPriceSnap`（取代并删除 `nearestHighLowSnap`）
- **明确删除旧符号**：删除 `DrawingDragSnap.nearestHighLowSnap(...)`，全仓调用统一迁移至 `nearestPriceSnap(...)`，不保留两套磁吸入口。
- 签名：
  ```swift
  public static func nearestPriceSnap(
      targetPoint: CGPoint,
      visibleCandles: ArraySlice<KLineCandle>,
      startIndex: Int,
      mapper: CoordinateMapper,
      targets: DrawingSnapTargets = .all,
      thresholdPt: CGFloat = snapRadiusPt
  ) -> DrawingSnapMatch?
  ```
- 规则：
  - 若 `targets.isEmpty` 直接返回 `nil`；其余边界校验（`targetPoint` 有限、`thresholdPt > 0`、`!visibleCandles.isEmpty`、`mainChartFrame` 与 `candleStep` 与 `priceSpan > 0` 有限正值）保持 fail-closed。
  - 遍历 `visibleCandles`（reveal-safe 切片），每根仅扫描 `targets` 中开启的价位（`.high` / `.low` / `.open` / `.close`，跳过非有限值），计算 2D 屏幕欧氏距离 `hypot(x - targetPoint.x, y - targetPoint.y)`，保留 `dist <= thresholdPt` 的候选。
  - **确定性破平局**（`isBetterCandidate`）：
    1. 距离更小优先（`distance < bestDistance`）；
    2. `candleIndex` 更小优先；
    3. 同根 K 线等距时，按 `kind.tieBreakRank` 升序（**`H (0) > L (1) > C (2) > O (3)`**）。

#### 4. `DrawingNodeDrag.resolvePayload` 连续视口焦点与全模式矩阵
- 签名扩展（新增默认参数 `snapTargets: DrawingSnapTargets = .all`）：
  ```swift
  static func resolvePayload(
      drawing: DrawingObject,
      owner: DrawingSession.NodeDragOwner,
      translation: CGPoint,
      mapper: CoordinateMapper,
      tool: any DrawingTool,
      visibleCandles: ArraySlice<KLineCandle>,
      startIndex: Int,
      snapEnabled: Bool,
      snapTargets: DrawingSnapTargets = .all
  ) -> ResolvedNodeDrag?
  ```
- 公共前置量：
  - `let effectiveY = DrawingDragSnap.smoothedVerticalTranslation(translation.y)`
  - `let smoothedTranslation = CGPoint(x: translation.x, y: effectiveY)`
  - `let allowSnap = snapEnabled && !snapTargets.isEmpty && effectiveY != 0`
  - 磁吸探测坐标 `candidatePoint` 纵坐标取 `mapper.priceToY(basePrice) + effectiveY`（保证磁吸探测点与平滑扣除死区后的视觉位置同心，避免出现 1.5pt 错位）。
- **连续水平视口焦点助手 `continuousFocalIndex(baseX:rawTranslationX:mapper:)`**：
  - 计算 `rawIdx = Double(vp.startIndex) + Double((baseX + rawTranslationX - vp.pixelShift) / vp.geometry.candleStep)`；
  - 若非有限则返回 `Double(vp.startIndex)`；否则夹紧至 `visibleIndexBounds(mapper: mapper)`（或 `[vp.startIndex, vp.startIndex + max(0, vp.visibleCount - 1)]`）。
- **各 `NodeDragMode` 行为矩阵（全部保留 D134d / D137 不变量）**：
  - **`.singleAnchor`（`.horizontal`）**：锚点 `candleIndex` 沿用 `anchorDelta.index` 经 `clampIndex`（水平线全局跨面板，锚点自身仅承载价格语义）；命中磁吸时仅替换 `price = match.price`（过 `producesRealNode` 校验，未通过则 fail-closed 回退并置 `snapMatch = nil`）；`loupeFocus.focalCandleIndex = (finalMatch != nil) ? Double(finalMatch!.candleIndex) : continuousFocalIndex(baseX: owner.grabPoint.x, rawTranslationX: rawTranslation.x, mapper: mapper)`，`focalPrice = finalAnchor.price`。**设计理由**：`.horizontal` 为纯价位磁吸，保持锚点原 `candleIndex` 语义不变，同时在命中时将放大镜焦点迁至提供该价位的源 K 线（`Double(finalMatch!.candleIndex)`），使用户清晰看到准星锁在对应 K 线的 H/L/O/C 顶点上。
  - **`.singleAnchor`（其余 6 个节点工具：`.trend` / `.channel` / `.rect` / `.polyline` / `.golden` / `.wave`）**：命中磁吸替换 `(match.candleIndex, match.price)` 并经 `producesRealNode` 门控；未命中时锚点仍按整数 `candleIndex` 落格，但 `loupeFocus.focalCandleIndex` 取 `continuousFocalIndex(baseX: mapper.indexToX(base.candleIndex), rawTranslationX: rawTranslation.x, mapper: mapper)`；命中时锁定 `Double(finalAnchor.candleIndex)`，`focalPrice = finalAnchor.price`。
  - **`.timeRulerHorizontal`**：同步更新双端 `syncedPrice`；命中磁吸须满足 `match.candleIndex != otherOld.candleIndex`、落入 `visibleIndexBounds` 且 `tool.isVisible`；`loupeFocus.focalCandleIndex` 命中时取 `Double(movedFinal.candleIndex)`、未命中时取 `continuousFocalIndex(baseX: mapper.indexToX(movedOld.candleIndex), rawTranslationX: rawTranslation.x, mapper: mapper)`，`focalPrice = movedFinal.price`。
  - **`.textTail`**：命中磁吸须通过 `textTailProducesReal`，否则 fail-closed 回退；`loupeFocus.focalCandleIndex` 命中取 `Double(finalTail.candleIndex)`、未命中取 `continuousFocalIndex(baseX: mapper.indexToX(oldTail.candleIndex), rawTranslationX: rawTranslation.x, mapper: mapper)`，`focalPrice = finalTail.price`。
  - **`.textTranslate`**：维持 P3 刚体平移（不触发放大镜、不磁吸）。
  - **`.cycleSpacing` / `.translateAll`（`.cycle`）**：不做 OHLC 磁吸；保留主图平滑预览（`nodeDragTranslationX`）与松手整数落格；放大镜 `focalCandleIndex` 改用连续跟随：`continuousFocalIndex(baseX: mapper.indexToX(baseFocusIndex), rawTranslationX: translation.x, mapper: mapper)`（`baseFocusIndex` 对 `.cycleSpacing` 取 `oldA1.candleIndex`，对 `.translateAll` 取 `cycleNearestSegmentIndex(drawing: drawing, grabX: owner.grabPoint.x, delta: 0, mapper: mapper) ?? old0`），`focalPrice = (priceRange.min + priceRange.max) * 0.5`，`showCycleVerticalGuide = true`。
  - **`.fib`**：维持不触发放大镜、不磁吸。

---

### D198：放大镜动态倍率、`DrawingLoupeCanvasView` 实时预览复用与预览数据源（`DrawingLoupeGeometry.swift` + `DrawingLoupeView.swift` + `ChartContainerView.swift`）

#### 1. `DrawingLoupeState` 与 `DrawingLoupeLayout`（`DrawingLoupeGeometry.swift`）
- **`DrawingLoupeState`**：
  - `public let draggingDrawingID: DrawingID?`（由非空改为可选；拖动时传被拖画线 ID，设置预览态为 `nil`）
  - 新增 `public let headerTitle: String`（默认 `"局部放大"`，预览态传 `"放大预览"`）
  - 新增 `public let trailingBadgeText: String?`（默认 `nil`；预览态传 `String(format: "%.1fx", normalizedMag)`）
- **`DrawingLoupeLayout`**：
  - 网格视觉间距：**明确删除旧静态方法 `DrawingLoupeLayout.verticalGridStepPt(magnification:)`**，统一改为固定常量 `public static let visualHorizontalGridStepPt: CGFloat = 24.0`（不再随倍率放大量化步进网格线）。
  - `buildState(...)` 新增带默认值的 `magnification: CGFloat = DrawingDragSnap.defaultLoupeMagnification` 参数（取代当前 `DrawingLoupeGeometry.swift:172` 写死的 `DrawingDragSnap.loupeMagnification`），内部经 `DrawingDragSnap.normalizedLoupeMagnification(magnification)` 规整后写入 `DrawingLoupeState`；既有 `zoomedMapper(...)` 已具备 `magnification: CGFloat` 参数，默认指向 `DrawingDragSnap.defaultLoupeMagnification`。
  - 新增静态预览构造器：
    ```swift
    public static func buildPreviewState(
        scheme: AppColorScheme,
        magnification: CGFloat,
        sourceViewport: ChartViewport?,
        visibleCandles: ArraySlice<KLineCandle>?,
        displayScale: CGFloat
    ) -> DrawingLoupeState
    ```
    - `normalizedMag = DrawingDragSnap.normalizedLoupeMagnification(magnification)`；
    - 当 `sourceViewport != nil`、`visibleCandles != nil && !visibleCandles.isEmpty` 且 `sourceViewport.geometry.candleStep > 0`、`priceRange.max > priceRange.min` 且均为有限值时：
      - 直接复用当前面板的 `sourceViewport` 与 `visibleCandles`（**仅含当前已揭示真实 K 线**）；
      - 取 `focusOffset = min(visibleCandles.count - 1, max(0, visibleCandles.count - 3))`，聚焦于 `focalCandleIndex = Double(sourceViewport.startIndex + focusOffset)` 与该根 K 线中价 `(candle.high + candle.low) * 0.5`。
    - 否则（如首页全局设置或主图尚无 K 线数据）兜底使用内置确定性示例序列 `previewFallbackCandles`（16 根贴近真实涨跌形态的示例 `KLineCandle`，`startIndex = 0`、`candleStep = 12`、`candleWidth = 8.4`、`gap = 3.6`、`mainChartFrame = CGRect(x: 0, y: 0, width: 320, height: 180)`），聚焦第 `11` 根示例 K 线中心。
    - 固定返回：`headerTitle = "放大预览"`、`trailingBadgeText = String(format: "%.1fx", normalizedMag)`、`draggingDrawingID = nil`、`drawings = []`、`snapMatch = nil`、`showCycleVerticalGuide = false`。

#### 2. `DrawingLoupeCanvasView` 渲染扩展与 `DrawingLoupePreviewView`（`DrawingLoupeView.swift`）
- **`DrawingLoupeCanvasView`**：
  - `drawMagnifiedGrid`：改以 `DrawingLoupeLayout.visualHorizontalGridStepPt`（`24pt`）为中心对称柔和辅助横线（dark alpha `0.22` / light alpha `0.28`），竖线对齐可见 K 线中心，消除密网格跳格视觉噪音。
  - `drawDrawings`：仅在 `!state.drawings.isEmpty` 时调用 `KLineView.drawDrawings(...)`。
  - `drawFocusOverlay`：仅当 `let draggingDrawing` 非空时绘制画线节点圆点；**中心十字准星始终绘制**（拖动态命中磁吸时绿线+绿环，预览态或未磁吸时使用柔和准星）。
  - `drawHeaderPills`：左侧绘 `state.headerTitle`；右侧若 `state.snapMatch != nil` 绘绿底 `match.badgeText`，否则若 `state.trailingBadgeText != nil` 绘中性半透胶囊 `trailingBadgeText`（显示如 `"2.2x"`）。
- **新增 `DrawingLoupePreviewView: UIViewRepresentable`**：
  - 直接承载并复用 `DrawingLoupeCanvasView`（禁用交互 `isUserInteractionEnabled = false`，固定高度约 `114pt`）；
  - `updateUIView` 将最新 `DrawingLoupeState` 同步赋给 `DrawingLoupeCanvasView`（内部仅在 `oldValue != state` 时触发 `setNeedsDisplay()`），拖动倍率滑块过程中逐档即时重绘（零延迟响应每一 `0.1x` 档位变化）。

#### 3. `DrawingSession` 预览数据源与 `ChartContainerView` 发布（`DrawingSession.swift` + `ChartContainerView.swift`）
- `DrawingSession` 新增纯值快照类型（`Equatable, Sendable`）：
  ```swift
  public struct LoupePreviewSource: Equatable, Sendable {
      public let viewport: ChartViewport
      public let visibleCandles: ArraySlice<KLineCandle>
      public let displayScale: CGFloat
  }
  ```
- 存储与访问：
  - `@ObservationIgnored private var previewSources: [Int: LoupePreviewSource] = [:]`（与 `viewportMappers` 同构，避免写入时触发 SwiftUI body 不必要重算）；
  - `func setPreviewSource(_ source: LoupePreviewSource?, panel: PanelId)`（`internal`）；
  - `func previewSource(for preferredPanel: PanelId) -> LoupePreviewSource?`（`internal`：优先返回 `preferredPanel`，空时回落另一面板）。
- `ChartContainerView.rebuildRenderState` 与 `handleNodeDrag`：
  - 在 `newState.visibleCandles.isEmpty` 或退化 bounds 早退分支同步调用 `session.setPreviewSource(nil, panel: panel)`；
  - 在有效渲染分支同步调用 `session.setPreviewSource(DrawingSession.LoupePreviewSource(viewport: newState.viewport, visibleCandles: newState.visibleCandles, displayScale: view.traitCollection.displayScale), panel: panel)`；
  - `syncLoupeForResolvedDrag` 消费已解析的 `ResolvedNodeDrag` 结果，仅向 `DrawingLoupeLayout.buildState(...)` 透传 `magnification: session.loupeMagnification`；
  - `ChartContainerView.handleNodeDrag` 内的全部 **3** 处 `DrawingNodeDrag.resolvePayload` 调用点（`.began`、`.changed`、`.ended`/`.cancelled`）统一显式透传 `snapTargets: session.snapTargets`。

---

### D199：`DrawingGlobalDefaults`、`DrawingSession`、`DrawingEditRouter` 扩展与局内隔离持久化

#### 1. `DrawingGlobalDefaults` 扩展（`Models/DrawingGlobalDefaults.swift`）
- 新增字段（保持 `public init` 向后兼容默认参数）：
  ```swift
  public var snapEnabled: Bool
  public var snapTargets: DrawingSnapTargets
  public var loupeMagnification: CGFloat
  public var geometricStyles: [DrawingToolType: DrawingDefaultStyle]
  public var textStyle: DrawingTextDefaultStyle

  public init(
      snapEnabled: Bool = true,
      snapTargets: DrawingSnapTargets = .all,
      loupeMagnification: CGFloat = DrawingDragSnap.defaultLoupeMagnification,
      geometricStyles: [DrawingToolType: DrawingDefaultStyle] = [:],
      textStyle: DrawingTextDefaultStyle = DrawingTextDefaultStyle()
  )
  ```
- `normalized()`：保留 `snapEnabled` 与 `snapTargets`，对 `loupeMagnification` 调用 `DrawingDragSnap.normalizedLoupeMagnification(loupeMagnification)`。
- `resetAll()`：`self = .default`（同步重置 `snapEnabled = true`、`snapTargets = .all`、`loupeMagnification = 2.2` 与全部 11 工具）。`resetTool(_:)` 仍只重置单工具，不影响吸附与倍率。
- **`settingsRowSummary()`**：
  - 吸附片段：
    - `!snapEnabled` → `"吸附关"`
    - `snapEnabled && snapTargets.isEmpty` → `"吸附未选"`
    - `snapEnabled && snapTargets == .all` → `"吸附开"`
    - `snapEnabled` 部分勾选 → `"吸附 \(snapTargets.compactTag)"`
  - 倍率片段：当 `loupeMagnification != DrawingDragSnap.defaultLoupeMagnification` 时追加 `" · \(String(format: "%.1fx", loupeMagnification))"`；
  - 有自定义工具时前缀 `"已自定义 \(customCount) 项 · "`。
  - （出厂默认严格保持返回 `"吸附开"`，兼容已有测试。）
- **容错 JSON v1 编解码（继续 `JSONSerialization`，零 schema 迁移，严格守住 G7）**：
  - `encodeJSONString()` 新增：
    - `"snapTargets": ["high": normalizedSelf.snapTargets.high, "low": normalizedSelf.snapTargets.low, "open": normalizedSelf.snapTargets.open, "close": normalizedSelf.snapTargets.close]`
    - `"loupeMagnification": Double(normalizedSelf.loupeMagnification)`
  - `decodeTolerant(from:)`:
    - 旧 P6 JSON 缺 `"snapTargets"` → 回落 `.all`；缺 `"loupeMagnification"` → 回落 `2.2`；
    - `"snapTargets"` 为字典时逐键调用 `decodeStrictBool`（拒数字 `0`/`1` 与字符串），缺键或非 Bool 时仅该键回落 `true`；非字典回落 `.all`；
    - `"loupeMagnification"` 新增 `decodeStrictFiniteDouble(_:)`（排除 `CFBoolean`、字符串、NaN/Inf），合法数值经 `DrawingDragSnap.normalizedLoupeMagnification` 夹取与 0.1 步进规整，非法回落 `2.2`。
- `SettingsDAOImpl` 与 `InMemorySettingsDAO`：无需更改表结构或 key，`saveSettings` 在 `normalizedDrawingDefaults == .default` 时删键、否则持久化完整 JSON，`resetCapital` 保留，`repairAllToDefaults` 清除恢复默认。

#### 2. `DrawingSession` 扩展与 5 入口开局注入（`Drawing/DrawingSession.swift`）
- 新增 `@Observable` 状态（只读 `public private(set)`）：
  - `public private(set) var snapTargets: DrawingSnapTargets = .all`
  - `public private(set) var loupeMagnification: CGFloat = DrawingDragSnap.defaultLoupeMagnification`
- 构造器与 `seedGlobalDefaults(_:)`：
  ```swift
  public init(
      snapEnabled: Bool = true,
      snapTargets: DrawingSnapTargets = .all,
      loupeMagnification: CGFloat = DrawingDragSnap.defaultLoupeMagnification
  ) {
      self.snapEnabled = snapEnabled
      self.snapTargets = snapTargets
      self.loupeMagnification = DrawingDragSnap.normalizedLoupeMagnification(loupeMagnification)
  }

  func seedGlobalDefaults(_ defaults: DrawingGlobalDefaults) {
      let normalized = defaults.normalized()
      snapEnabled = normalized.snapEnabled
      snapTargets = normalized.snapTargets
      loupeMagnification = normalized.loupeMagnification
      textDefaultStyle = normalized.textStyle
      stylesByTool = normalized.geometricStyles
      let targetTool = activeDrawingTool ?? .horizontal
      let seededCurrent = normalized.style(for: targetTool)
      fallbackDefaultStyle = seededCurrent
      defaultStyle = seededCurrent
  }
  ```
- 新增 `internal` mutator（严格遵守 `DrawingSessionSourceGuardTests` 零 `public func` 约束）：
  - `func setSnapTargets(_ targets: DrawingSnapTargets)`
  - `func setLoupeMagnification(_ magnification: CGFloat)`（内部写入 `DrawingDragSnap.normalizedLoupeMagnification(magnification)`）
- `TrainingSessionCoordinator` 既有 5 大入口（Normal 新开/续局、Replay 新开/续局、Review 进入/恢复）均已统一调用 `seedDrawingGlobalDefaults(on:)`，自动获得 `snapTargets` 与 `loupeMagnification` 注入。

#### 3. `DrawingEditRouter` 扩展（`Drawing/DrawingEditRouter.swift`）
- 将 `snapToggleEnabled(engine:)` 更名为语义更准确的 `drawingSettingsEnabled(engine:)`：
  ```swift
  static func drawingSettingsEnabled(engine: TrainingEngine) -> Bool {
      !nodeDragInFlight(engine: engine) && engine.drawingSession.drawingModeActive
  }
  ```
- 局内设置写入路由（均显式包含 `nodeDragInFlight(` 与 `session.set...(`，绝不触碰 `SettingsStore`）：
  - `setSnapEnabled(_ enabled: Bool, engine: TrainingEngine) -> Bool`（保留）
  - `@discardableResult static func setSnapTargets(_ targets: DrawingSnapTargets, engine: TrainingEngine) -> Bool`
  - `@discardableResult static func setLoupeMagnification(_ magnification: CGFloat, engine: TrainingEngine) -> Bool`

---

### D200：底栏 🔒 职责收敛 + 右侧 `⚙️` 设置键 + 局内设置浮层（`DrawingModeBar.swift` + `DrawingSettingsPopover.swift` + `TrainingView.swift`）

1. **移除 `DrawingSnapPopover.swift`**。
2. **`DrawingBottomBar`（`DrawingModeBar.swift`）**：
   - 移除 `snapToggleEnabled`、`onLongPressLock`、`suppressNextLockTap` 及全部长按/拖动消歧手势；
   - 🔒 恢复纯粹职责：`Button(action: onToggleLock) { Image(systemName: lockIsOn ? "lock" : "lock.open") }.accessibilityLabel(lockIsOn ? "解锁" : "锁定").disabled(!lockEnabled)`；
   - `Spacer(minLength: 4)` 之后最右侧新增第 6 键 `⚙️`：
     ```swift
     Button(action: onToggleSettings) {
         Image(systemName: "gearshape")
     }
     .accessibilityLabel("画线设置")
     .disabled(!settingsEnabled)
     ```
   - 新增参数：`let settingsEnabled: Bool`、`let onToggleSettings: () -> Void`（保留合理默认值或直接由 `TrainingView` 传入）；
   - 使用 `HStack(spacing: 6)` 与 `.padding(.horizontal, 12)`，确保在 390pt 屏宽下左侧 5 键 + 右侧 `⚙️` 键间距均衡不拥挤，维持 `BottomBarMetrics.height` 固定高度；**390pt 屏宽预算**：`[类型 ▾]`（约 `82pt`）+ 4 个带边框图标键（`4 × 40 = 160pt`）+ 5 个 `6pt` 间距（`30pt`）+ `Spacer(minLength: 4)`（`>= 4pt`）+ `⚙️` 图标键（约 `40pt`）+ `.padding(.horizontal, 12)`（`24pt`）= 约 `340pt <= 390pt`，富余 `~50pt`。
3. **局内与首页复用的核心控件 `DrawingSnapLoupeControlsView`（新建 `UI/DrawingSnapLoupeControlsView.swift`，纯值+回调注入，无 `TrainingEngine` / `SettingsStore` 耦合；内含 `#if canImport(UIKit)` 包裹 `DrawingLoupePreviewView`）**：
   - **明确接口签名**：
     ```swift
     struct DrawingSnapLoupeControlsView: View {
         let snapEnabled: Bool
         let snapTargets: DrawingSnapTargets
         let magnification: CGFloat
         let previewSource: DrawingSession.LoupePreviewSource?
         let effectiveScheme: AppColorScheme
         let isEditingEnabled: Bool
         let onSetSnapEnabled: (Bool) -> Void
         let onSetSnapTargets: (DrawingSnapTargets) -> Void
         let onSetMagnification: (CGFloat) -> Void
     }
     ```
     - **双宿主接线**：局内 `DrawingSettingsPopover` 将回调直连至 `DrawingEditRouter.setSnapEnabled` / `setSnapTargets` / `setLoupeMagnification`（读 `engine.drawingSession`，不写 `SettingsStore`）；首页 `SettingsDrawingDefaultsView` 将开关回调直连至 `applyDraftChange(..., debounced: false)`、滑块回调直连至 `applyDraftChange(..., debounced: true)`。
   - **价格吸附总开关**：左侧标题 `"价格吸附"` + 右侧绿色 `Toggle`（`.tint(Self.snapGreen)`，与 `DrawingSnapPopover` 一致 `#34C759`）；
   - **OHLC 4 个独立价位开关**：等宽 4 列胶囊按钮行（`"最高 H"` / `"最低 L"` / `"开盘 O"` / `"收盘 C"`），带选中/未选中边框与填充色；
     - **决策 3A 联动**：当总开关关闭时，4 个按钮保持原有选中态展示但整体 `.opacity(0.42)` 且 `.disabled(true)`（不修改原组合）；当总开关开启且 4 个开关均关闭时，总开关保持开启并在下方展示提示 `"未勾选任何价位，当前不会触发吸附"`；
   - **放大镜倍率滑块**：标题 `"放大镜倍率"` + 右侧等宽数值 `"%.1fx"` + `Slider(value: ..., in: 1.5...3.5, step: 0.1)` + 底部 `1.5x` / `2.2x` / `3.5x` 刻度提示；
   - **实时预览区**：约 `114pt` 高圆角容器，在 `#if canImport(UIKit)` 下挂载 `DrawingLoupePreviewView(state: DrawingLoupeLayout.buildPreviewState(...))`，拖动滑块过程中逐档即时重绘，实时反馈放大效果。
4. **`DrawingSettingsPopover`（新建 `UI/DrawingSettingsPopover.swift`）**：
   - 透明全屏点按空白收起层（`Color.black.opacity(0.001).contentShape(Rectangle()).onTapGesture(perform: onDismiss)`），与 P4 一致由全屏透明遮罩吸收弹窗外第一次点击完成收起；
   - 悬浮在底栏上方右侧（`.bottomTrailing`，`.padding(.trailing, 12)`，`.padding(.bottom, BottomBarMetrics.height + 8)`，`frame(maxWidth: 336)`）的圆角材质卡片；
   - 顶部栏显示 `"画线设置"` + `"仅本局生效"` 胶囊标识，主体嵌入 `DrawingSnapLoupeControlsView`，并将 `session.previewSource(for: activePanel)` 作为弹窗打开时的时间点快照喂入实时预览（tick 推进或周期切换时自动收起弹窗，确保预览不陈旧）。
5. **`TrainingView.swift` 接线与自动收起（原地修改既有 6 处 `.onChange`，严禁新增重复 `.onChange`）**：
   - `@State private var drawingSettingsPresented = false`（取代 `snapMenuPresented`）；
   - 点击 `⚙️` 时先执行 `_ = DrawingEditRouter.commitOrCancelTextEdit(engine: engine)` 再执行 `drawingSettingsPresented.toggle()`；点击底栏其它按钮（`类型` / `🔒` / `🗑` / `↩` / `↪`）时顺带写 `drawingSettingsPresented = false`；
   - **自动收起全覆盖（严格复用既有 `.onChange` 位置，零重复声明）**：
     - 点击浮层外空白区域（`DrawingSettingsPopover` 底层透明遮罩）；
     - 原地改写 5 处既有 `.onChange` 处理器中的 `snapMenuPresented = false` 为 `drawingSettingsPresented = false`（`upperPanel.period`、`lowerPanel.period`、`drawingModeActive`、`globalTickIndex`、`nodeDragOwner != nil`），并在既有 `isPolylineDraftActive` 处理器体内新增一行 `drawingSettingsPresented = false`（严禁新增重复 `.onChange`）：
       1. `.onChange(of: engine.upperPanel.period)`（切主图周期）
       2. `.onChange(of: engine.lowerPanel.period)`（切副图周期）
       3. `.onChange(of: engine.drawingSession.drawingModeActive)`（退画线模式：块内无条件写 `drawingSettingsPresented = false`，**严禁出现 `if`**，满足 `TrainingViewShellSourceGuardTests.drawingModeOnChangeStaysUnconditional`）
       4. `.onChange(of: engine.drawingSession.isPolylineDraftActive)`（进入折线草稿模式，保留在 `globalTickIndex` 之前）
       5. `.onChange(of: engine.tick.globalTickIndex)`（tick 推进）
       6. `.onChange(of: engine.drawingSession.nodeDragOwner != nil)`（开始拖动节点，保留在 `globalTickIndex` 之后，守住 `DrawingStylePanelSourceGuardTests.lifecycleOnChangeHandlersUseFailClosedPendingNotClear` 切片）；
   - 挂载位置：保持在 `TrainingView` 外层 `.overlay(alignment: .bottomTrailing)`（位于 `showsTradeButtons && isDrawingActive && !isPolylineDraftBarActive` 门控下，确保复盘模式 D19 不暴露且不污染 `ChartPanelsContainer` 内 `DrawingStylePanel` 守卫切片）。

---

### D201：首页 `SettingsDrawingDefaultsView` 排布与实时预览（决策 2A）

1. **`ScrollView` 内新增第 3 张卡片 `snapAndLoupeCard`**：
   - 位于 `parametersCard` 下方，统一样式 `HomeSurfaceTheme.cardBackground`、`RoundedRectangle(cornerRadius: 16, style: .continuous)` 与 `HomeSurfaceTheme.hairline` 描边；
   - 卡片标题行保留既有 `SettingsRowBadge(systemName: "magnet", color: HomeSurfaceTheme.lossColor(for: colorScheme))` 与标题 `"吸附与放大镜"`（使 `SettingsDrawingDefaultsSourceGuardTests` 对 `HomeSurfaceTheme.lossColor` 与 `"吸附"` 的源码锚定继续自然成立，零绕过）；
   - 内嵌 `DrawingSnapLoupeControlsView`（`previewSource: nil` → `DrawingLoupePreviewView` 渲染内置示例 K 线与十字准星，**绝不引用 `KLineView` / `TrainingEngine` / `RenderStateBuilder`**，守住 `SettingsDrawingDefaultsSourceGuardTests` 隔离断言）；
   - 离散开关（总开关、H/L/O/C 4 子开关）走 `applyDraftChange(..., debounced: false)` 立即落盘；倍率滑块走 `applyDraftChange(..., debounced: true)`（120ms 防抖合并写盘，本地 `@MainActor draftDefaults` 当帧回显并触发 `DrawingLoupePreviewView` 逐档即时重绘），`onDisappear` 时由既有 `flushPendingDraftOnDisappear()` 补刷落盘。
2. **`dockedBottomBar` 精简**：
   - 移除原底部的单行 `吸附` 卡片，仅保留 `Divider()` + `toolSelectorGrid`（6+5），避免 390pt 屏宽下固定底栏高度过大。
3. **重置与 Toast**：
   - 右上角「恢复默认」确认项文案由 `"恢复全部画线默认（含吸附）"` 更新为 `"恢复全部画线默认（含吸附与倍率）"`，点击执行 `resetAllDefaults()`（还原 11 工具 + `snapEnabled = true` + `snapTargets = .all` + `loupeMagnification = 2.2`）。

---

### D202：受影响的源码守卫、测试矩阵、Catalyst 基线与全量门禁

#### 1. 源码守卫更新清单
| 守卫测试 | 变更内容 | 处理方式 |
|---|---|---|
| `DrawingInteractionUISourceGuardTests.bottomBarHasExactlyFiveKeys` | 底栏由 5 键扩展为 5+1（6 键），🔒 移除长按并恢复 `.disabled(!lockEnabled)` | 更新按钮数断言 `== 6`，验证 🔒 恢复 `.disabled(!lockEnabled)` 且不再包含 `onLongPressLock`/`snapToggleEnabled`，校验右侧 `gearshape` / `"画线设置"` / `.disabled(!settingsEnabled)`；`trainingViewWiresSnapToRouter` 更新为校验 `drawingSettingsEnabled`、`setSnapEnabled`、`setSnapTargets`、`setLoupeMagnification` 与 `DrawingSettingsPopover` |
| `NodeDragSourceGuardTests` G14 | `DrawingEditRouter` 新增 `setSnapTargets` 与 `setLoupeMagnification`，`snapToggleEnabled` 更名 `drawingSettingsEnabled` | 更新 `engineWriteAPILiterals` 增加 `"session.setSnapTargets("` 与 `"session.setLoupeMagnification("`；`writes` 11→13（+`setSnapTargets`, +`setLoupeMagnification`），`enabled` 7→7（`-snapToggleEnabled`, `+drawingSettingsEnabled`）；新函数体内均字面包含 `nodeDragInFlight(` |
| `SettingsDrawingDefaultsSourceGuardTests` | `SettingsDrawingDefaultsView` 移出底部旧吸附行、引入共用控件与倍率实时预览、`DrawingSession` 新增 `setSnapTargets`/`setLoupeMagnification` | 更新 `settingsDrawingDefaultsViewGuards`（验证包含 `DrawingSnapLoupeControlsView`、`HomeSurfaceTheme.lossColor`、`"吸附"`、`"恢复全部画线默认（含吸附与倍率）"`、保持禁用类型隔离清单）；更新 `modelAndSessionGuards` 校验 `snapTargets` / `loupeMagnification` 与非 `public` mutator（`setSnapTargets`、`setLoupeMagnification`） |
| 其余既有源码守卫 | `DrawingSessionSourceGuardTests`、`DrawingStylePanelSourceGuardTests`、`TrainingViewShellSourceGuardTests`、`NodeDragSourceGuardTests` G13/G15、G1/G5/G7/T2b、`SettingsServerViewSourceGuardTests`、`TrackDUIViewSourceGuardTests` | 全数保持原有约束与全绿，不破坏任何既有源码守卫与契约不变量 |

#### 2. 既有行为测试修订/替换清单与新增单元测试矩阵
- **既有行为测试修订/替换清单（随 P4.1 契约升级同步演进，不保留并行双轨语义）**：
  - `DrawingDragSnapTests`：
    - `verticalQuantizationSteps`（`:86-96`）→ 替换为 `smoothedVerticalTranslationDeadZoneAndContinuousFollow`（验证 `|dy| <= 1.5` 归零与越过 `1.5pt` 连续线性跟随，删除对已移除 `quantizeVerticalTranslation` 的引用）；
    - `highLowSnapRadiusAndBadge`（`:101-149`）→ 升级为 `ohlcSnapEnabledTargetsAndBadges`（原断言不吸附开/收盘改写为按 `snapTargets` 校验 O/C 开关生效与 `"吸附 O/C/H/L %.2f"` 文案）；
    - `deterministicTieBreak`（`:151-185`）→ 升级为覆盖同根 K 线四价位重合时 **`H > L > C > O`** 决胜与最小 `candleIndex` 破平局；
    - `snapFailClosedBounds`（`:187-198`）→ 将调用点由已删除的 `nearestHighLowSnap` 迁至 `nearestPriceSnap`；
    - `verticalQuantizedStepIsLinearWithoutRoundtripDrift`（`:236-276`）→ 改为验证扣除 `1.5pt` 死区后的连续位移逐位线性无 roundtrip 漂移；
    - 未磁吸场景下放大镜 `focalCandleIndex` 断言（`:313`、`:350`、`:444`）→ 更新为连续浮点 `focalCandleIndex`（并在命中磁吸时精确锁定整数目标 `candleIndex`）。
  - `DrawingLoupeGeometryTests`：
    - `:188-208` 将 `snapToggleEnabled` 更新为 `drawingSettingsEnabled`，并新增固定 `visualHorizontalGridStepPt == 24.0` 与动态 `magnification` 对 `zoomedMapper` 步长影响的校验。
  - `DrawingLoupeIntegrationTests`：
    - 既有固定垂直位移拖拽集成用例改用超过 `1.5pt` 死区后的连续跟随与 OHLC 开关/动态倍率断言。
- **Host `swift test`（`ios/Contracts`）**：
  - `DrawingDragSnapTests`：
    - 1.5pt 微死区与扣除死区后的连续垂直跟随（`|dy| <= 1.5` 逐位保原价，`translation == .zero` 恒等，越过 1.5pt 连续无跳格，D134d 回归）；
    - OHLC 四价位独立开关分别命中/屏蔽（仅开 O/C、仅开 H/L、四项全关即使 `snapEnabled == true` 也返回 `nil`）；
    - 同根 K 线多价位重合等距破平局严格遵循 **`H > L > C > O`**，徽章文案分别匹配 `"吸附 H/L/O/C %.2f"`；
    - 倍率归一化 `normalizedLoupeMagnification`（`< 1.5` 夹到 `1.5`、`> 3.5` 夹到 `3.5`、0.1 步进四舍五入、NaN/Inf 回落 `2.2`）；
    - 连续水平视口焦点 `focalCandleIndex`（非磁吸时连续浮点推进，命中磁吸时精准落点；`.cycle` 连续横向焦点跟随；D137 `.real` 门控与 fail-closed 回归）。
  - `DrawingLoupeGeometryTests`：
    - 动态倍率透传 `buildState(..., magnification: 3.1)` → `zoomedMapper` 验证步长/视口跨度比例；
    - `buildPreviewState` 双分支（真实可见 K 线聚焦与 `nil`/空切片时内置示例蜡烛兜底、`headerTitle == "放大预览"`、`trailingBadgeText == "3.1x"`、`draggingDrawingID == nil`）；
    - `DrawingSession` 构造与 `setSnapTargets` / `setLoupeMagnification`、`DrawingEditRouter.drawingSettingsEnabled` 与拖动中拒改门控。
  - `DrawingGlobalDefaultsTests` & `DefaultSettingsDAOTests`：
    - `snapTargets` / `loupeMagnification` 归一化、`resetAll` 还原、`resetTool` 不波及、`settingsRowSummary` 组合分支；
    - 旧 P6 JSON（无 `snapTargets` / 无 `loupeMagnification`）向前兼容解码回落 `.all` 与 `2.2`；
    - 损坏类型（`snapTargets` 非字典、单键为 `0`/`1`/字符串、`loupeMagnification` 为 `true`/`"2.5"`/`NaN`/越界 `9.0`）容错解析；
    - `SettingsDAOImpl` SQLite 持久化往返、`resetCapital` 保留与 `repairAllToDefaults` 清理。
  - `DrawingSessionGlobalDefaultsTests`：
    - 5 大对局入口均完整注入 `snapEnabled` + `snapTargets` + `loupeMagnification`；
    - 局内经 `DrawingEditRouter` 修改吸附开关、OHLC 开关与放大镜倍率后，**`settingsStore.settings.drawingGlobalDefaults` 保持原样不回写**；新开下一局仍使用全局配置。
- **Mac Catalyst UIKit 集成测试（`DrawingLoupeIntegrationTests`）**：
  - 倍率注入（如 `2.8x`）透传至 `activeLoupeState.magnification`；
  - 仅开启 `close` 开关时精准吸附收盘价、关闭 `snapEnabled` 或 4 项全关时不吸附；
  - `ChartContainerView.rebuildRenderState` 同步发布 `previewSource` 并在 `DrawingLoupePreviewView` / `DrawingLoupeCanvasView` 有效渲染；
  - **390pt 底栏适配测试**：在 `UIHostingController(rootView: DrawingBottomBar(...))` 宿主的 `390pt` 宽度约束下验证不裁剪、无越界挤压与 6 键可完整布局。

#### 3. 基线同步与端到端门禁
- 同步更新 `.github/scripts/catalyst-uikit-baseline.txt`、`.github/scripts/catalyst-total-baseline.txt`、`.github/scripts/fixtures/`（若基线测试数或测试名变化）、`.github/scripts/catalyst-gate.test.sh` 与 `docs/superpowers/acceptance/2026-09-01-finalize-alert-truthful-exit.md`。
- 全量门禁命令：
  1. `cd ios/Contracts && swift test`
  2. Mac Catalyst `xcodebuild test` + `bash .github/scripts/catalyst-gate.sh` + `bash .github/scripts/catalyst-gate.test.sh`
  3. iOS Simulator App `xcodebuild build`（`generic/platform=iOS Simulator`, `CODE_SIGNING_ALLOWED=NO`）
  4. `./scripts/quality-check.sh --swift --incremental --base origin/main --enforce-mode lint`

### P4.1b 交互与倍率精细化补充（D203）

1. **D203.1 密集 K 线自适应横向磁吸 + 镜头连续跟随**：
   - `DrawingDragSnap` 新增 `minHorizontalSnapRadiusPt = 5.0`、`horizontalSnapStepRatio = 0.65` 与 `effectiveHorizontalSnapRadius(candleStep:verticalThresholdPt:)`，将横向命中窗口限定为 `min(verticalThresholdPt, max(candleStep * 0.65, 5.0))`，防止一屏 80 根密集 K 线（步距 ~`4.3pt`）跨 5~6 根 K 线抢吸。
   - `DrawingNodeDrag` 在命中吸附时仅把画线节点 `payload` 吸到目标 K 线价位，放大镜镜头 `(focalCandleIndex, focalPrice)` 始终跟随连续手指位置平滑推进，彻底消除跨 K 线跳格顿挫。
2. **D203.2 放大镜横纵真等比放大 + 首页 80 根密度校准**：
   - `DrawingLoupeLayout.zoomedMapper` 按 `loupeBounds.height / sourceViewport.mainChartFrame.height` 缩放纵向价格跨度，保证横纵方向均为精确 `M` 倍。
   - `buildPreviewState` 兜底样本校准为 80 根确定性 K 线（视口 `350×225`，`candleStep = 4.375pt`，`focalCandleIndex = 58.0`），与训练局默认密度 1:1 一致。
3. **D203.3 放大镜极简视觉规范**：
   - 移除 `DrawingLoupeView` 准星中心额外的 `8.5pt` 绿色圆环，仅保留画线真实节点手柄与贯穿整个放大镜边界的全幅十字准星（`bounds.minX...maxX`、`bounds.minY...maxY`）；
   - 全幅十字准星交点经 `DrawingLoupeLayout.reticleCenter` 始终锁定到被拖 `.real` 节点中心，并先于 `DrawingNodeRenderer.draw` 绘制，使十字线从可拖动节点中心引出、与节点始终保持同步；无匹配真实节点（如设置预览态）时回落视口中心 `(midX, midY)`；
   - 移除左上角 `"局部放大"` / `"放大预览"` 文字胶囊（`DrawingLoupeState.headerTitle` 默认 `nil`），吸附状态通过准星/边框高亮与右上角 `"吸附 H/L/O/C %.2f"` 角标呈现。
4. **D203.4 首页「画线设置」两大框排布**：
   - 移除 `SettingsDrawingDefaultsView` 底部悬停条 `dockedBottomBar`，整页合并为上下「画线参数」「吸附与放大镜」两大卡片；「画线参数」卡内按「6+5 工具图标网格 → 预览画布 → 样式参数」顺序排列（方案 A）。

---

## §2 并行隔离与禁止修改清单

- ⛔ 严禁修改：`HomeView.swift`、`HomeAssetCardView.swift`、`HomeContent.swift`、`AppRootView.swift`、`AppRouter*.swift`、`RecordRepository*`、`Analytics*`、`APIClient*`、`AppConfig.swift`、`AppContainer.swift`、`Settlement*`。
- ⛔ 严禁修改：`backend/**`、`docs/runbooks/**`、`.github/workflows/**`。
- ⛔ 严禁修改：`CONTRACT_VERSION` 或新增 SQLite schema 迁移。

---

## §3 独立评审记录（L2 Spec Review）

| Round | Reviewer | Model / Tier | Mode | Verdict | Summary |
|---|---|---|---|---|---|
| 1 | `go_glm53` (`omp_review`) | `opencode-go/glm-5.3` / `high` | `repository_read_only` (`read,grep,glob`) | `CHANGES_REQUIRED` | 指出 2 Major（`M1` 明确删除旧 API 与枚举待修订测试；`M2` 复用既有 6 处 `.onChange` 不得新增重复切片）、6 Minor（`m1` `handleNodeDrag` 3 处 `resolvePayload`、`m2` `HomeSurfaceTheme.lossColor` 锚定、`m3` 0.1 步进即时重绘措辞、`m4` `.horizontal` 焦点理由、`m5` 共用控件纯值签名、`m6` 390pt 宽度预算）与 2 Suggestions（`s1` 预览快照时效、`s2` 透明遮罩首击吸收）。已在当前修订版全部关闭，待 Round 2 复审。 |
| 2 | `go_glm53` (`omp_review`) | `opencode-go/glm-5.3` / `high` | `repository_read_only` (`read,grep,glob`) | `CHANGES_REQUIRED` | R1 10 项全关闭，0 Critical/Major；指出 3 Minor + 1 Suggestion 文本准确性问题（D198.3 `syncLoupeForResolvedDrag` 不直接调 `resolvePayload`、D200.5 为 5 处改写 + `isPolylineDraftActive` 1 处新增、D202.2 删去不存在的 `verticalGridStepPt` 测试断言引用、D198.1 `buildState` 复用既有 `magnification` 参数），均已修正，待 Round 3 复审。 |
| 3 | `go_glm53` (`omp_review`) | `opencode-go/glm-5.3` / `high` | `repository_read_only` (`read,grep,glob`) | `CHANGES_REQUIRED` | R2 3 项 Minor 全关闭，0 Critical/Major；纠偏 D198.1 中 `buildState` 原无 `magnification` 参数而是新增带默认值参数（`zoomedMapper` 原已有该参数），已修正，按 `review-routing` §4 授权扩展 Round 4 复审。 |
| 4 | `go_glm53` (`omp_review`) | `opencode-go/glm-5.3` / `high` | `repository_read_only` (`read,grep,glob`) | `PASS` | R3 Minor 1（D198.1 `buildState` 新增默认倍率参数）核验闭合；0 Critical / 0 Major / 0 Minor；仅 1 条非阻塞 Suggestion（`zoomedMapper` 现有默认表达为等价兼容别名 `DrawingDragSnap.loupeMagnification`）。 |

```text
Review: P4.1 Spec (docs/superpowers/specs/2026-12-05-drawing-tools-P4-1-snap-loupe-settings-design.md)
Tier: L2
Reviewer requested: omp_review / opencode-go / glm-5.3 / high (repository_read_only: read,grep,glob)
Runtime observed: provider=opencode-go, model=glm-5.3, stopReason=stop, errors=none, tools={R1:{read:34,grep:17,glob:4}, R2:{read:14,glob:4,grep:26}, R3:{read:7,grep:4,glob:1}, R4:{read:6,grep:4}} (server-side billing/effort telemetry not independently observable)
Reason: W3 Spec 阶段独立 L2 评审（含数据结构扩展、UI 改造、局内/首页双宿主状态流及源码守卫切片兼容性）
Outcome: PASS
Rounds: 4 / 4 / 6
Failed invocations: 0 (standard sandbox blocked omp as expected; retried cleanly via BypassSandbox)
Fallback / escalation: none
Budget extensions: Round 4 (4 / 6), justified by R3 closing all prior Minors and surfacing 1 concrete factual API discrepancy in D198.1 (buildState vs zoomedMapper magnification parameter), repaired before re-review and passed in R4.
Unresolved blockers: none (1 non-blocking Suggestion recorded for implementation clarity)
```
