# 轨道 A · A1：折线草稿画制中直接拖动已有节点调整（文华财经风格）设计规格书

**日期**: 2026-12-05（Rev 3：补齐 NodeDragPayload / NodeDragMode 全仓穷举分支、G8 `.began` 结构与 `drawPendingDrawing` 调用兼容）
**分支**: `feat/drawing-polyline-draft-node-drag`（基于 `origin/main` `94bcc643`）
**工作流**: W3 Full（Spec → 独立 L2 Spec Review → Plan → 独立 L2 Plan Review → TDD 实施 → 独立 L2 Pre-PR Review）
**范围与约束**:
- 仅限非复盘模式（`flow.mode != .review`，D34/P5）下 `.polyline` 折线草稿画制阶段（`isPolylineDraftActive == true`）。
- 不修改 `CONTRACT_VERSION`、`Models.swift`、`backend/**`、`Home*`、`Settings*`、`Analytics*`、`Settlement*`，不新增 SQLite 迁移。
- **轨道 B（B1）严格隔离**：严禁修改 `Geometry.swift`、`RenderStateBuilder.swift` 中的 `geometryCore` / `offsetBounds` / `makeViewport` / `CoordinateMapper` 水平布局逻辑，以及 `KLineView+AxisGrid.swift`、`KLineView+Candles.swift`、`KLineView+Volume.swift`、`KLineView+MACD.swift`。

---

## §0 背景、已对齐交互细节与方案选型

### 0.1 现状痛点与现有基础

当前 `.polyline` 折线进入草稿画制模式（`DrawingSession.isPolylineDraftActive == true`，底部切换为 `PolylineDraftBottomBar`：「取消划线 / 完成划线 / 回退 / 前进」）后：
1. `DrawingSession.pendingAnchors` 已通过 `DrawingPendingGeometry.elements(anchors:mapper:)` 在 `KLineView+Drawing.drawPendingDrawing` 中渲染出线段与实心/空心节点；
2. 但 `DrawingEditRouter.nodeDragPreconditions` 在第 120 行对 `isPolylineDraftActive` 返回 `false` 阻断，导致用户在点击「完成划线」正式落盘成 `DrawingObject` 之前，无法直接按住并拖动已落下的草稿锚点；
3. `DrawingSession` 的草稿前进/回退逻辑（`pendingRedoAnchors`）仅支持「追加/撤销最后一个锚点」，尚不能表达对中间或已有节点的拖动调整。

与此同时，仓内已有成熟的 P4/P4.1 节点拖动、放大镜与 OHLC 吸附基础设施：
- `DrawingNodeGeometry`（`visualDiameter = 7pt`、`hitRadius = 11pt`、`NodeMark` `.real`/`.proxy`、`nearestNode`）
- `DrawingNodeDrag`（D134d 基于起手平移增量 `anchorDelta` 的无反算位移、D137 `.real` 投影幂等夹取 `clampPrice`/`clampIndex`、P4.1 1.5pt 垂直死区与 OHLC 吸附 + 连续焦点索引 `continuousFocalIndex`）
- `DrawingLoupeGeometry` / `DrawingLoupeView`（P4 放大镜视口、`zoomedMapper`、十字准星、同心圆环 `◎` 与 OHLC 吸附标签）
- `ChartGestureArbiter`（`onHasNodeDragCandidate` / `onNodeDrag` 仲裁单指节点拖动 vs K 线平移，D138 多指中断保护）
- `NodeDragSourceGuardTests`（G2–G15）与 `DrawingSessionSourceGuardTests` 等结构门禁测试

### 0.2 用户已确认的交互决策（1A / 2A / 3A）

1. **决策 1A（起手命中分离与单击已有节点）**：
   - 在折线草稿激活期间：
     - 手指在草稿 `.real` 节点 `11pt` 命中半径外**拖动画布** → 维持 D32 既有的 K 线水平平移/垂直滑屏；
     - 在草稿 `.real` 节点 `11pt` 命中半径外**单击空白处** → 继续追加新拐点；
     - 手指在草稿 `.real` 节点 `11pt` 命中半径内**按住并拖动** → 截获手势直接拖动该节点，实时更新草稿折线预览、联动 P4/P4.1 局部放大镜与 OHLC 吸附开关；
     - 在草稿 `.real` 节点 `11pt` 命中半径内**轻点未拖动** → 吞掉追加拐点（避免原地叠落重复点），并将同心聚焦环 `◎` 切换到该节点。
2. **决策 2A（草稿回退/前进栈语义）**：
   - 升级折线草稿内存级历史栈为步骤模型 `PolylineDraftStep`（`.append(DrawingAnchor)` 与 `.move(index: Int, from: DrawingAnchor, to: DrawingAnchor)`），与正式图元的 `DrawingsDelta` 栈彻底隔离。
   - 仅当拖动 `.ended` 提交且净变化非零（`newAnchor != oldAnchor`）时才压入一条 `.move` 并清空草稿 redo 栈；若回原位零变化或手势被取消（`.cancelled` / D138 / 所有权失配），既不压栈也不破坏现有 redo 栈。
   - 点击「回退」将 `.append` 或 `.move` 逆操作；支持一路回退到 0 个锚点，且按 Q4 维持 `isPolylineDraftActive == true` 与 `pendingAnchorPanel` 不变；点「完成划线」正式落盘时清空草稿历史栈并压入一条常规 `.add(Polyline)` 到主撤销栈。
3. **决策 3A（单锚草稿、范围边界与同心聚焦环 `◎`）**：
   - 单锚草稿（`pendingAnchors.count == 1`）即允许按住拖动与放大镜/OHLC 吸附联动（渲染单节点 + 同心聚焦环 + 放大镜十字准星，0 条预览线段）；松手后保持草稿态可继续拖动或点击空白追加第 2 个及后续锚点；「完成划线」仍维持 Q5/§5.4 规则要求 `pendingAnchors.count >= 2`。
   - 严格限定为 `.polyline` 草稿态；其他固定锚数工具（趋势线/黄金分割/矩形等）保持既有行为不变。
   - 同心聚焦环 `◎`：拖动草稿节点期间主图与放大镜同步显示在该节点；松手保留在最后一次被拖动的节点（或单击选中的既有节点）；追加新锚点后迁移到最新落下的锚点；撤销/重做后聚焦到受影响或末尾锚点。

### 0.3 架构方案对比

| 方案 | 描述 | 优缺点与决策 |
|---|---|---|
| **方案 1（选定）：复用 `ChartGestureArbiter` + `DrawingSession.NodeDragOwner` + P4.1 管线** | 扩展 `DrawingSession.NodeDragMode` 新增 `.polylineDraftAnchor`，扩展枚举 `NodeDragPayload` 新增 `.polylineDraft(original:current:)`，复用既有 `nodeDragCandidate: NodeDragOwner?` 与 `ChartContainerView` 状态机 | 零平行手势状态机，天然继承 D138 多指中断、D140 惯性减速结算、P4/P4.1 吸附/死区/放大镜，严格受 G2–G15 结构门禁保护，改动最小且完全隔离轨道 B |
| 方案 2（否决）：在 `handleDrawingTap` 外新增独立识别器 | 另起草稿专用识别器绕过 `ChartGestureArbiter` | 违反单源手势仲裁，极易引发与 D32/D138 捏合冲突及主图平移竞争 |
| 方案 3（否决）：拖动 `.changed` 期间直接原地修改 `pendingAnchors` | 不经过 `nodeDragPayload` 预览而在 `.changed` 写入 `pendingAnchors` | 破坏 D134d（缺少稳定 `original` 基准）、`.cancelled` 难以无痕恢复、高频写触发 SwiftUI 视图树重算 |

---

## §1 详细设计（D203–D208）

### D203：`DrawingSession` 草稿步骤历史栈、聚焦索引与 `.polylineDraftAnchor` 拖动态

**目标文件**: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingSession.swift`

1. **草稿步骤模型、历史栈、聚焦索引与哨兵 ID**：
   ```swift
   public enum PolylineDraftStep: Equatable, Sendable {
       case append(DrawingAnchor)
       case move(index: Int, from: DrawingAnchor, to: DrawingAnchor)
   }
   ```
   - 新增存储属性（全部非 `@ObservationIgnored`，参与 `@Observable` 依赖追踪）：
     - `public private(set) var pendingDraftUndoStack: [PolylineDraftStep] = []`
     - `public private(set) var pendingDraftRedoStack: [PolylineDraftStep] = []`
     - `public private(set) var polylineDraftFocusedNodeIndex: Int?`
   - 兼容投影与谓词：
     - 将既有 `pendingRedoAnchors` 改为只读计算属性：`public var pendingRedoAnchors: [DrawingAnchor] { pendingDraftRedoStack.compactMap { if case .append(let a) = $0 { return a } else { return nil } } }`，保持既有 `PolylineDraftRouterTests` 与 `TrainingEngine.restoreDrawingSessionAfterPeriodChange`（其自身还判定了 `isPolylineDraftActive`）零破坏兼容；
     - 新增只读属性 `public var canUndoPolylineDraftStep: Bool { !pendingDraftUndoStack.isEmpty }` 与 `public var canRedoPolylineDraftStep: Bool { !pendingDraftRedoStack.isEmpty }`。
   - **草稿哨兵 `DrawingID`（遵守 `Models/DrawingEnums.swift:4` `public typealias DrawingID = String`）**：
     - 仿照 `TextTool.draftPreviewID = "__text_draft_preview__"`（`TextTool.swift:49` / `DrawingSession.textDraftPreviewID`）的既有 String sentinel 范式：
       ```swift
       static let polylineDraftPreviewID: DrawingID = "__polyline_draft_preview__"
       ```
     - 满足 `DrawingSession` 非空 ID 门禁（`!id.isEmpty`），绝不写入 `engine.drawings`。

2. **`NodeDragMode` 与枚举 `NodeDragPayload` 扩展（含全仓穷举分支清零）**：
   - `NodeDragMode` 新增 `case polylineDraftAnchor`（索引直接由既有的 `NodeDragOwner.anchorIndex: Int` 承载，不重复存索引）。
     - **全仓 `NodeDragMode` 穷举 `switch` 覆盖清单（共 2 处，其余 tuple switch 含 `default:`）**：
       1. `DrawingNodeDrag.computePayload`（`DrawingNodeDrag.swift:240`）：`case .polylineDraftAnchor: return nil`（fail-closed，草稿走专用 `resolvePendingPayload`）；
       2. `DrawingNodeDrag.resolvePayload`（`DrawingNodeDrag.swift:418`）：`case .polylineDraftAnchor: return nil`（同上，fail-closed）。
   - `NodeDragPayload` 为 `enum`，新增 case：
     ```swift
     case polylineDraft(original: DrawingAnchor, current: DrawingAnchor)
     ```
     - **全仓 `NodeDragPayload` 穷举 `switch` 覆盖清单（共 4 处，已全仓 grep 验证）**：
       1. `DrawingSession.nodeDragCurrent`（`DrawingSession.swift:271`）：`case .polylineDraft(_, let current): return current`；
       2. `RenderStateBuilder.applyNodeDragOverride`（`RenderStateBuilder.swift:293`）：`case .polylineDraft: return d`（保持 G10 零写入不变量，且因 `selectedDrawingID` 守卫实际不可达）；
       3. `DrawingLoupeLayout.applyPayload`（`DrawingLoupeGeometry.swift:340`）：`case .polylineDraft: return d`（结构上走 `buildPendingPolylineState`，fail-closed 不变）；
       4. `ChartContainerView.finalizeAndCommit`（`ChartContainerView.swift:649`，D208 显式按 `commitDraftMove` 处理）。

3. **严格 `internal` 的 `DrawingSession` 变更方法（遵守 `DrawingSessionSourceGuardTests` 无新增 `public func` 守卫）**：
   - `addAnchor(_ anchor: DrawingAnchor, panel: PanelId)`：
     - 在既有 `if let owner = pendingAnchorPanel, owner != panel { discardPendingAnchors() }` 与 `pendingAnchors.append(anchor)`、`pendingAnchorPanel = panel` 之后：
     - `pendingDraftRedoStack.removeAll()`（清空 redo）；
     - **仅当 `tool == .polyline` 时**：`isPolylineDraftActive = true`、`pendingDraftUndoStack.append(.append(anchor))`、`polylineDraftFocusedNodeIndex = pendingAnchors.count - 1`（非 `.polyline` 工具绝不向草稿栈压入 `.append`）。
   - `commitPolylineDraftNodeMove(index: Int, to newAnchor: DrawingAnchor)`（仅由 `ChartContainerView.finalizeAndCommit` 在 `.ended` 调用）：
     - 防御检查 `drawingModeActive && mode == .draw && activeDrawingTool == .polyline && isPolylineDraftActive && pendingAnchors.indices.contains(index)`；
     - `let oldAnchor = pendingAnchors[index]`；若 `newAnchor == oldAnchor` **直接早返回**（不压入 `.move`，**不清空** `pendingDraftRedoStack`）；
     - 写入 `pendingAnchors[index] = newAnchor`，压入 `.move(index: index, from: oldAnchor, to: newAnchor)` 到 `pendingDraftUndoStack`，清空 `pendingDraftRedoStack`，置 `polylineDraftFocusedNodeIndex = index`。
   - `focusPolylineDraftNode(at index: Int?)`：
     - 仅当 `isPolylineDraftActive` 时更新 `polylineDraftFocusedNodeIndex`（若 `index` 非空则要求 `pendingAnchors.indices.contains(index)`）。
   - 保持既有方法名 `undoPendingAnchor() -> Bool` 与 `redoPendingAnchor() -> Bool`（保留 `DrawingSessionSourceGuardTests` 原 mutator 名称稳定）：
     - `undoPendingAnchor()`：从 `pendingDraftUndoStack.popLast()` 取一步：
       - `.append(let anchor)`：先校验 `pendingAnchors.last == anchor`（不匹配则防御性直接返回 `false`，不修改两栈与 `pendingAnchors`）；匹配后弹出末尾元素并压入 `pendingDraftRedoStack`；聚焦环更新为 `pendingAnchors.isEmpty ? nil : pendingAnchors.count - 1`；
       - `.move(let index, let from, _)`：若 `!pendingAnchors.indices.contains(index)` 则丢弃该失效步骤并直接返回 `false`（不压入 redo 栈）；否则回写 `pendingAnchors[index] = from`、压入 `pendingDraftRedoStack`，设 `polylineDraftFocusedNodeIndex = index`。
     - `redoPendingAnchor()`：从 `pendingDraftRedoStack.popLast()` 取一步：
       - `.append(let anchor)`：追加 `anchor` 到 `pendingAnchors`，压入 `pendingDraftUndoStack`，设 `polylineDraftFocusedNodeIndex = pendingAnchors.count - 1`；
       - `.move(let index, _, let to)`：若 `!pendingAnchors.indices.contains(index)` 则丢弃该失效步骤并直接返回 `false`；否则写入 `pendingAnchors[index] = to`、压入 `pendingDraftUndoStack`，设 `polylineDraftFocusedNodeIndex = index`。
   - `discardPendingAnchors()`：
     - 清空 `pendingAnchors`、`pendingAnchorPanel`、`pendingDraftUndoStack`、`pendingDraftRedoStack`、`polylineDraftFocusedNodeIndex = nil`、`isPolylineDraftActive = false`、`clearTextEdit()`、`nodeDragQuantizedCandleDelta = nil`、`setActiveLoupeState(nil)`；
     - 若 `nodeDragOwner?.mode == .polylineDraftAnchor`，调用 `endNodeDrag()` 清理进行中的草稿节点拖动（注：`TrainingEngine.restoreDrawingSessionAfterPeriodChange` 本身也会无条件调用 `endNodeDrag()`，此处形成幂等双保险；**同步更新 `NodeDragSourceGuardTests` G13** `endNodeDrag()` 期望调用数 `2 → 3` 并补充只清理 `.polylineDraftAnchor` 的专项守卫）。
   - **G15 守卫保持**：`nodeDragOwner = ` 赋值语句全文件仍仅出现在 `beginNodeDrag` 与 `endNodeDrag` 两处。

---

### D204：`DrawingPendingGeometry` 统一渲染节点与命中测试（D131 / D137 单一真源）

**目标文件**: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingPendingGeometry.swift`

- 新增静态方法：
  ```swift
  static func hitTestNode(
      anchors: [DrawingAnchor],
      point: CGPoint,
      mapper: CoordinateMapper,
      hitRadius: CGFloat = DrawingNodeGeometry.hitRadius
  ) -> Int?
  ```
- 实现复用 `elements(anchors: anchors, mapper: mapper).marks` 传入 `DrawingNodeGeometry.nearestNode(to: point, among: marks, radius: hitRadius)`：
  - 与 `KLineView+Drawing.drawPendingDrawing` 完全同源，自动过滤 `.proxy` 越界节点，仅命中可视区 `.real` 节点；确定性最小距离优先、平距取较小索引；
  - 单锚（`anchors.count == 1`）时产出 1 个 `NodeMark` 与 0 条 `Segment`，天然支持单锚命中与拖动。

---

### D205：`DrawingNodeDrag` 草稿节点增量拖动、D137 夹取与 P4.1 吸附核心抽离复用

**目标文件**: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingNodeDrag.swift`

针对既有 `DrawingNodeDrag` 中 `producesRealNode`/`clampPrice`/`clampIndex`（`private`、耦合 `DrawingObject + DrawingTool`）以及 `resolveSingleAnchor`（`DrawingNodeDrag.swift:476`、`private`）的真实形状，做纯粹无重复的锚点空间重构：

1. **抽离共享锚点空间纯计算核（`private`/`internal` helper）**：
   - `clampPrice(_ a: DrawingAnchor, mapper: CoordinateMapper) -> DrawingAnchor`：原 `clampPrice(_:in:anchorIndex:mapper:tool:)` 仅使用 `mapper`（未使用 `drawing`/`anchorIndex`/`tool`），直接降参供两者共用。
   - `clampIndex(_ a: DrawingAnchor, mapper: CoordinateMapper, producesReal: (DrawingAnchor) -> Bool) -> DrawingAnchor?`：原双向搜索与像素舍入窗口边界逻辑不变，参数化真实节点判据闭包。
   - `draggedAnchorCore(old: DrawingAnchor, translation: CGPoint, mapper: CoordinateMapper, producesReal: (DrawingAnchor) -> Bool) -> DrawingAnchor?`：执行 D134d 位移增量 + 幂等检查 + `clampPrice` + `clampIndex`；既有 `draggedAnchor(...)` 与新 `draggedPendingAnchor(...)` 共用此核心。
   - `resolveSingleAnchorCore(base: DrawingAnchor, baseX: CGFloat, focalBaseX: CGFloat, anchorIndex: Int, smoothedAnchor: DrawingAnchor, rawTranslation: CGPoint, smoothedTranslation: CGPoint, mapper: CoordinateMapper, visibleCandles: ArraySlice<KLineCandle>, startIndex: Int, allowSnap: Bool, snapTargets: DrawingSnapTargets, snapCandidateCandleIndex: (DrawingSnapMatch) -> Int, producesReal: (DrawingAnchor) -> Bool, wrapPayload: (DrawingAnchor) -> DrawingSession.NodeDragPayload) -> ResolvedNodeDrag`：
     - 复用 P4.1 垂直平滑、OHLC 吸附 `DrawingDragSnap.nearestPriceSnap(...)`、`producesReal` 安全验证以及 `continuousFocalIndex(baseX: focalBaseX, rawTranslationX: rawTranslation.x, mapper: mapper)`；
     - 既有 `resolveSingleAnchor`（`DrawingNodeDrag.swift:476`）保留 `.horizontal` 的 `baseX = owner.grabPoint.x` / `smoothedAnchor.candleIndex` 逻辑并传入 `.single($0)`；
     - 草稿节点路径 **严禁继承 `.horizontal` 的 `grabPoint.x` 分支**：固定使用 `baseX = mapper.indexToX(base.candleIndex)`、`focalBaseX = baseX`、`snapCandidateCandleIndex = { $0.candleIndex }`，并传入 `.polylineDraft(original: base, current: $0)`。

2. **新增草稿节点公开/内部 API**：
   - `public static func producesRealPendingNode(anchor: DrawingAnchor, in anchors: [DrawingAnchor], anchorIndex: Int, mapper: CoordinateMapper) -> Bool`：替换副本第 `anchorIndex` 项，检查 `DrawingPendingGeometry.elements(anchors: copy, mapper: mapper).marks` 中是否存在 `.real(anchorIndex, _)`。
   - `public static func draggedPendingAnchor(anchors: [DrawingAnchor], anchorIndex: Int, translation: CGPoint, mapper: CoordinateMapper) -> DrawingAnchor?`：经由 `draggedAnchorCore` 计算并夹取（单锚/多锚统一适用）。
   - `static func resolvePendingPayload(anchors: [DrawingAnchor], anchorIndex: Int, translation: CGPoint, mapper: CoordinateMapper, visibleCandles: ArraySlice<KLineCandle>, startIndex: Int, snapEnabled: Bool, snapTargets: DrawingSnapTargets = .all) -> ResolvedNodeDrag?`：
     - 复用 `DrawingDragSnap.smoothedVerticalTranslation(translation.y)`（P4.1 1.5pt 死区）与 `allowSnap = snapEnabled && !snapTargets.isEmpty && effectiveY != 0`，经 `draggedPendingAnchor` 与 `resolveSingleAnchorCore` 返回 `ResolvedNodeDrag(payload: .polylineDraft(original: base, current: finalAnchor), snapMatch: ..., loupeFocus: ...)`。

---

### D206：主图渲染、聚焦环 `◎` 同步与实时预览投影

**目标文件**:
- `ios/Contracts/Sources/KlineTrainerContracts/Render/KLineRenderState.swift`
- `ios/Contracts/Sources/KlineTrainerContracts/Render/RenderStateBuilder.swift`
- `ios/Contracts/Sources/KlineTrainerContracts/Render/KLineView+Drawing.swift`

**轨道 B 边界声明**：严禁修改 `RenderStateBuilder.swift` 的 `geometryCore`、`offsetBounds`、`makeViewport` 及 `CoordinateMapper` 水平计算逻辑。

1. **`KLineRenderState` 新增只读字段**：
   - `public let pendingSelectedNodeIndex: Int?`（init 默认 `nil`）。
2. **`RenderStateBuilder` 实时草稿覆盖与聚焦索引**：
   - 在 `make` 中组装 `visiblePendingAnchors` 前读取 `drawingSession.nodeDragOwner`：若 `mode == .polylineDraftAnchor` 且 `drawingSession.isPolylineDraftActive`、`case .polylineDraft(_, let currentAnchor) = drawingSession.nodeDragPayload` 且 `effectivePendingAnchors.indices.contains(owner.anchorIndex)`，仅在局部变量副本上替换 `effectivePendingAnchors[owner.anchorIndex] = currentAnchor`（零状态写入 `DrawingSession`）；
   - 计算 `pendingSelectedNodeIndex`：仅当 `drawingSession.isPolylineDraftActive` 时，若存在 `.polylineDraftAnchor` 的 `owner` 则取 `owner.anchorIndex`，否则取 `drawingSession.polylineDraftFocusedNodeIndex`（校验 `indices.contains`）；
   - 既有正式图元的 `applyNodeDragOverride`（`RenderStateBuilder.swift:289` 依赖 `owner.drawingID == session.selectedDrawingID`）与 `renderSelectedNodeIndex` 在 `.draw` 阶段无选中图元时天然 fail-closed，无需添加冗余早返回，在 `VisibleDrawingsAnchorIdentityGuardTests` 中加注释说明即可。
3. **`KLineView+Drawing.swift` 绘制联动**：
   - 抽出可复用渲染辅助 `drawPendingElements(anchors: [DrawingAnchor], style: DrawingDefaultStyle, in ctx: CGContext, mapper: CoordinateMapper, scheme: AppColorScheme, focusedNodeIndex: Int?)`（供主图 `drawPendingDrawing` 与放大镜共用）；
   - `drawPendingDrawing` 新增带默认值的参数 `selectedNodeIndex: Int? = nil`，内部按 `let effectiveSelected = selectedNodeIndex ?? (pendingAnchors.isEmpty ? nil : pendingAnchors.count - 1)` 确定聚焦环索引，并在 `KLineView.draw(_:)` 中显式传入 `state.pendingSelectedNodeIndex`：既兼容 `DrawDrawingsDispatchTests.swift:341, 538` 既有不传参的直接调用及非折线工具 pending 锚点，又使折线草稿随 `state.pendingSelectedNodeIndex` 实时切换 `◎`（§3 将补充无拖/点默认归落最新锚点及拖动/点击切环渲染测试）。

---

### D207：P4/P4.1 局部放大镜联动（单锚 & 多锚草稿实时预览）

**目标文件**:
- `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingLoupeGeometry.swift`
- `ios/Contracts/Sources/KlineTrainerContracts/Render/DrawingLoupeView.swift`

1. **`DrawingLoupeState` 扩展**：
   - 新增两个带默认值 `nil` 的字段以兼容既有调用方：`public let pendingAnchors: [DrawingAnchor]?` 与 `public let pendingStyle: DrawingDefaultStyle?`。
2. **`DrawingLoupeLayout.buildPendingPolylineState(...)`**：
   - 复用既有 `loupeFrame(...)`、`zoomedMapper(...)`（`halfPriceSpan` 计算）与 `reticleCenter(...)`；
   - 根据 `resolved.payload`（`.polylineDraft(_, let current)`）在局部变量上生成更新后的 `[DrawingAnchor]`，计算放大视口下的 `pendingMarks = DrawingPendingGeometry.elements(anchors: updatedAnchors, mapper: zoomedMapper).marks` 并将 `reticleCenter` 锁定至正在拖动的 `anchorIndex` 对应 `.real` 节点；
   - `DrawingLoupeLayout.applyPayload` 仅作枚举完备性覆盖：`case .polylineDraft: return d`。
3. **`DrawingLoupeCanvasView` 绘制同步**：
   - 在 `draw(_:)` 中，当 `state.pendingAnchors` 与 `state.pendingStyle` 非空时，使用 `zoomedMapper` 与 `DrawingPendingGeometry.elements(anchors:pendingAnchors, mapper: zoomedMapper)`：
     - ≥2 锚时绘制折线预览线段；
     - 1 锚或多锚均调用 `DrawingNodeRenderer.draw(..., selectedNodeIndex: state.draggingNodeIndex)` 绘制实心/空心节点与同心聚焦环 `◎`；
     - `drawFocusOverlay` 复用既有十字准星 + P4.1 OHLC 吸附标签渲染，无需另写标签路径。

---

### D208：手势路由、Router 四键栏协同与 `ChartContainerView` 门禁合规

**目标文件**:
- `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingEditRouter.swift`
- `ios/Contracts/Sources/KlineTrainerContracts/Render/ChartContainerView.swift`

1. **`DrawingEditRouter.swift`（严格守卫 G4 与 G14）**：
   - **G4 保护**：`nodeDragPreconditions(engine:panel:point:)` 方法本体 **一字不改**！
   - 新增独立前置检查 `static func polylineDraftNodeDragPreconditions(engine: ChartTrainingEngine, panel: PanelId) -> Bool`：
     - 校验 `!nodeDragInFlight(engine: engine)`、`engine.flow.mode != .review`（D34/P5）、`engine.drawingSession.isPolylineDraftActive`、`engine.drawingSession.pendingAnchorPanel == panel`、`!engine.drawingSession.pendingAnchors.isEmpty`。
   - 新增 `static func handlePolylineDraftNodeTapIfHit(point: CGPoint, panel: PanelId, mapper: CoordinateMapper, engine: ChartTrainingEngine) -> Bool`：
     - 若 `!nodeDragInFlight(engine: engine)`、`engine.flow.mode != .review`、`engine.drawingSession.isPolylineDraftActive`、`engine.drawingSession.pendingAnchorPanel == panel`，且 `DrawingPendingGeometry.hitTestNode(anchors: engine.drawingSession.pendingAnchors, point: point, mapper: mapper)` 返回 `hitIdx`：
       调用 `engine.drawingSession.focusPolylineDraftNode(at: hitIdx)` 并返回 `true`（吞掉单击追加锚点）；否则返回 `false`。
   - **四键栏同步（严守 G14 与 `DrawingInteractionUISourceGuardTests`）**：
     - 保持 `isPolylineDraftBarActive`、`canCancelPolylineDraft`、`canFinishPolylineDraft`、`canUndoPolylineAnchor`、`canRedoPolylineAnchor` 谓词命名不变（`TrainingView.swift:354-358` 与 UI 测试零改动），其中 `canUndoPolylineAnchor` / `canRedoPolylineAnchor` 改为读取 `!nodeDragInFlight(engine: engine) && engine.drawingSession.canUndoPolylineDraftStep` / `canRedoPolylineDraftStep`——对纯追加历史而言 `!pendingDraftUndoStack.isEmpty` 与原 `!pendingAnchors.isEmpty` 严格等价，同时把 `.move` 节点微调步骤纳入使能判断；
     - `undoPolylineAnchor` / `redoPolylineAnchor` 保持直接调用 `engine.drawingSession.undoPendingAnchor()` / `redoPendingAnchor()`（不向 `DrawingEditRouter` 添加任何 `engine.` 写或违禁字面量，G14 的 13 个写入函数与 7 个使能谓词集合严格零变化）。

2. **`ChartContainerView.swift`（严格守卫 G2 / G3 / G5 / G6 / G8 / G9 / G11）**：
   - **G5 观测订阅**：`rebuildRenderState(bounds:)` 在 `guard bounds.width > 0` **之前**读取 `engine.drawingSession.polylineDraftFocusedNodeIndex`（同步更新 `DrawingSessionSourceGuardTests` 的 `rebuildRenderState` 观测断言列表）。
   - **单击拦截**：`handleDrawingTap` 在 `.draw` 分支内 `guard !DrawingEditRouter.nodeDragInFlight(engine: engine) else { return }` **之后**、进入 `inputController.tapToAnchor` **之前**，调用 `DrawingEditRouter.handlePolylineDraftNodeTapIfHit(point: point, panel: panel, mapper: mapper, engine: engine)`；若命中则 `rebuildRenderState(bounds: view.bounds)` 并 `return`（不追加重复拐点）。
   - **候选捕获与复核（继续直接复用既有 `private var nodeDragCandidate: DrawingSession.NodeDragOwner?`）**：
     - `captureNodeDragCandidate(at:)`（G2 / G3① / G8）：保持顶行 `nodeDragCandidate = nil`；先尝试 `nodeDragPreconditions` → 既有正式图元命中路径；若 `nodeDragPreconditions` 为 `false` 且 `DrawingEditRouter.polylineDraftNodeDragPreconditions(engine: engine, panel: panel)` 为 `true`，用同一局部 `mapper` 调用 `DrawingPendingGeometry.hitTestNode(anchors: engine.drawingSession.pendingAnchors, point: point, mapper: mapper)`，命中 `idx` 则写入：
       `nodeDragCandidate = DrawingSession.NodeDragOwner(panel: panel, drawingID: DrawingSession.polylineDraftPreviewID, anchorIndex: idx, grabPoint: point, mode: .polylineDraftAnchor)`。
       （严禁在此处调用 `settleDeceleration` 或 `rebuildRenderState`，遵守 G3①）。
     - `acceptNodeDragCandidate()`（G9）：若 `c.mode == .polylineDraftAnchor`，校验 `DrawingEditRouter.polylineDraftNodeDragPreconditions(engine: engine, panel: panel)` 且 `engine.drawingSession.pendingAnchors.indices.contains(c.anchorIndex)`（不重做几何命中，遵守 D140b）；非草稿分支保留既有 `nodeDragPreconditions(...)` 与 `selectedDrawingID == c.drawingID`（遵守 G9）。
     - **G8 精确 4 次 `nodeDragCandidate = nil`**：全文件继续严格维持 4 处（`captureNodeDragCandidate`、`onMultiTouchBegan`、`handleNodeDrag` `.began`×2）。
   - **`NodeDragLookup` 与 `activeNodeDrag()`（解决 B1 并严格遵守 G11）**：
     - `NodeDragLookup` 新增草稿就绪态 `case readyPending(owner: DrawingSession.NodeDragOwner, anchors: [DrawingAnchor], mapper: CoordinateMapper)`。
     - `activeNodeDrag()`（G11）：在 ① 来源检查 `guard let owner = session.nodeDragOwner, owner.panel == panel else { return .notOurs }` 之后，按 `owner.mode` 分支检查归属 ②：
       - `case .polylineDraftAnchor`:
         `guard session.isPolylineDraftActive, owner.panel == session.pendingAnchorPanel, owner.drawingID == DrawingSession.polylineDraftPreviewID else { finalizeNodeDragInPlace(owner); return .finalized }`
         `guard viewport.geometry.candleStep > 0, session.pendingAnchors.indices.contains(owner.anchorIndex) else { return .ownedButGeometryUnavailable(owner: owner) }`
         返回 `.readyPending(owner: owner, anchors: session.pendingAnchors, mapper: CoordinateMapper(...))`。
       - 其他模式：保留既有 `owner.drawingID == session.selectedDrawingID && owner.panel == session.selectedPanel` 与 `committedDraggableDrawing(drawingID:)`。
   - **`finalizeAndCommit` 与 `.began` / `.changed` / `.ended, .cancelled`（解决 B1、兼容 G3② / G6 / G11 / 订正 2 / 决策 2A）**：
     - 签名扩展为 `finalizeAndCommit(owner: DrawingSession.NodeDragOwner, payload: DrawingSession.NodeDragPayload?, commitDraftMove: Bool)`：
       - 先无条件调用 `engine.drawingSession.endNodeDrag()`；
       - 在 `case .polylineDraft(_, let current):` 中：**仅当 `commitDraftMove == true`**（即 `.ended` 正常松手；`.cancelled` 与 `finalizeNodeDragInPlace` 均为 `false`）时调用 `engine.drawingSession.commitPolylineDraftNodeMove(index: owner.anchorIndex, to: current)`。绝不传入哨兵 ID 调用 `engine.updateDrawingAnchor`！
     - `.began`（严守 G3② 顺序及 **G8 `.began` 精确 2 次 `nodeDragCandidate = nil` 结构**）：
       - 先按 `settleDeceleration(initiatedBy:)` → `rebuildRenderState` → `viewport` → `CoordinateMapper` 顺序准备 `mapper`（G3②）；
       - 抽取辅助函数 `resolveBeganNodeDrag(candidate:c, translation:translation, mapper:mapper, view:view, engine:engine)` 分发计算初帧 `ResolvedNodeDrag?` 与上下文（`.polylineDraftAnchor` 走 `DrawingNodeDrag.resolvePendingPayload(...)`，常规分支走 `committedDraggableDrawing` + `DrawingNodeDrag.resolvePayload(...)`）；
       - 在 `handleNodeDrag` `.began` 主体中仅写 **1 处**失败清理 `guard let c = nodeDragCandidate, let began = resolveBeganNodeDrag(...) else { nodeDragCandidate = nil; return }` 与 **1 处**成功消费清理 `nodeDragCandidate = nil`（确保 `.began` 内精确 2 次、全文件精确 4 次，绝不触犯 G8）；
       - 若存在 `staleOwner = session.nodeDragOwner`，先调用 `finalizeNodeDragInPlace(staleOwner)`（传 `commitDraftMove: false` 防陈旧误写），再 `session.beginNodeDrag(c, payload: resolved.payload)`（G6）；若为 `.polylineDraftAnchor`，同时 `session.focusPolylineDraftNode(at: c.anchorIndex)` 与 `syncLoupeForResolvedPendingDrag(...)`，最后 `rebuildRenderState(bounds: view.bounds)`。
     - `.changed`：在 `switch activeNodeDrag()` 中处理 `.readyPending(let owner, let anchors, let mapper)`，调用 `DrawingNodeDrag.resolvePendingPayload(...)`，更新 `nodeDragPayload`、`nodeDragTranslationX` 与放大镜后直接 `rebuildRenderState(bounds: view.bounds)`。
     - `.ended, .cancelled`：保持单一 `case .ended, .cancelled:`（遵守 G11），记 `let isCommitPhase = (phase == .ended)`：
       - `.readyPending(let owner, let anchors, let mapper)`：按 `DrawingNodeDrag.resolvePendingPayload(...)?.payload ?? session.nodeDragPayload`（保留订正 2 兜底）调用 `finalizeAndCommit(owner: owner, payload: payload, commitDraftMove: isCommitPhase)`；
       - `.ownedButGeometryUnavailable(let owner)`：调用 `finalizeAndCommit(owner: owner, payload: session.nodeDragPayload, commitDraftMove: isCommitPhase)`；
       - `.finalized` / `.notOurs`：直接 `return`（`.finalized` 已由 `finalizeNodeDragInPlace` 安全清槽且 `commitDraftMove: false`）。
       最后调用 `rebuildRenderState(bounds: view.bounds)`（注：放大镜隐藏由 `finalizeAndCommit` 内部 `endNodeDrag()` → `setActiveLoupeState(nil)` → `loupeObserver` 驱动，`rebuildRenderState` 负责同步主图恢复非拖动渲染）。

---

## §2 边界条件与结构门禁矩阵

### 2.1 核心边界场景

1. **单锚草稿（1 anchor）**：落下第 1 点后立即按住拖动，命中 `hitRadius=11pt` 成功，放大镜实时显示十字准星、单一节点、`◎` 及 OHLC 吸附标签；主图无线段但节点与 `◎` 实时移动；松手后仍可继续点击空白追加第 2 点；点「完成划线」仍被禁止（需 ≥2 锚）。
2. **多锚草稿中拖头/中/尾任意节点**：拖动中间第 `k` 点时，第 `k-1→k` 与 `k→k+1` 两段预览线同步实时拉伸变形；松手后聚焦环停留在第 `k` 点；继续单击空白追加第 `N+1` 点时，第 `N+1` 点正常接续在尾端，此前对第 `k` 点的调整被完整保留。
3. **轻点既有草稿节点（未产生拖拽位移）**：吞掉追加逻辑避免原地叠点，仅切换 `◎` 到被点击节点；随后拖动或继续空白落点均正常。
4. **手指起手在草稿节点之外拖动**：`captureNodeDragCandidate` 未命中节点，`ChartGestureArbiter` 正常路由给 K 线水平平移/缩放/垂直滑屏，不误加锚点也不误拖节点。
5. **零净变化或手势取消（`.cancelled` / D138 / 所有权切换）**：`.cancelled` 与 `finalizeNodeDragInPlace`（`commitDraftMove == false`）只清槽恢复原样，不提交 `.move` 也不清空 redo 栈；`.ended` 时若未跨过相邻 K 线且垂直处于 1.5pt 死区/吸附回原值导致 `newAnchor == oldAnchor`，`commitPolylineDraftNodeMove` 早返回，同样不压栈、不清空 redo 栈。
6. **草稿回退/前进与零锚保留（Q4）**：按顺序「落 A → 落 B → 拖 A 至 A' → 回退 → 回退 → 前进」可准确还原 `A'` 与聚焦环；继续回退到 0 个锚点时保持草稿 4 键栏与面板状态，再前进可逐级恢复。
7. **放大镜与 OHLC 吸附设置实时联动**：切换设置项或 P4.1 1.5pt 垂直死区期间，草稿节点拖动同等生效并输出一致的高/开/低/收标签。
8. **主撤销栈严格隔离**：整个草稿期间的落点、拖点、草稿回退/前进均不污染已落盘 `DrawingsDelta` 栈；仅当「完成划线」成功提交 `Polyline` 后才作为整体新增 1 条主撤销记录。
9. **D137 `.real` 边界与周期切换恢复**：拖动目标不可落在可视区间外造成无效伪锚点；草稿拖动或草稿期间切换周期时，`TrainingEngine.restoreDrawingSessionAfterPeriodChange()` 调用 `discardPendingAnchors()`（与 `endNodeDrag()` 形成幂等双保险）安全退出并清理所有草稿历史与残留拖动状态。

### 2.2 结构门禁合规检查矩阵

| 门禁文件 / 规则 | 影响评估与对策 |
|---|---|
| `DrawingSessionSourceGuardTests` | 所有新增 `DrawingSession` 方法严格为 `internal`（禁止 `public func`）；测试内补充对新增 mutator 与 `rebuildRenderState` 中 `polylineDraftFocusedNodeIndex` 的同步覆盖。 |
| `NodeDragSourceGuardTests` G2 / G3 / G6 / G9 / G11 | `captureNodeDragCandidate` 保持含 `hitTestNode(`、`nodeDragPreconditions(` 且不含 `DrawingHitTester`/`settleDeceleration`/`rebuildRenderState`；`.began` 保持 G3② 顺序；`.changed`/`.ended,.cancelled` 仅用 `activeNodeDrag()`。 |
| `NodeDragSourceGuardTests` G4 | **零修改 `nodeDragPreconditions`**，草稿检查独立放在 `polylineDraftNodeDragPreconditions`。 |
| `NodeDragSourceGuardTests` G8 | `ChartContainerView.swift` 内 `nodeDragCandidate = nil` 字面量保持精确 **4** 次。 |
| `NodeDragSourceGuardTests` G13 / G15 | G15（`nodeDragOwner =` 仅在 `beginNodeDrag` / `endNodeDrag`）保持 2 处；`discardPendingAnchors()` 条件调用 `endNodeDrag()` 时同步更新 G13 断言（2 → 3）及专项守卫。 |
| `NodeDragSourceGuardTests` G14 | `DrawingEditRouter.swift` 保持 `engineWriteFunctionNames`（13 个）与 `enabledPredicateNames`（7 个）精确匹配。 |
| `VisibleDrawingsAnchorIdentityGuardTests` | 既有 `applyNodeDragOverride` 的 `owner.drawingID == session.selectedDrawingID` 守卫在无选中草稿期天然 fail-closed，零影响 `visibleDrawings` 锚点标识。 |
| `DrawingInteractionUISourceGuardTests` / `DrawingAutoSelectSourceGuardTests` | 保留 `PolylineDraftBottomBar` 签名（不读取 `pendingRedoAnchors`）、手势入口及完成后自动选中行为不变。 |

---

## §3 验证与交付门禁

实施阶段按 TDD 先红后绿补齐 host 单元测试并跑通全部门禁：
1. **新增 / 扩充 Host 单元测试**（覆盖全部 9 个边界场景）：
   - `DrawingPendingGeometryTests`：单锚/多锚 `hitTestNode`（`.real` 命中、`.proxy` 拒绝、11pt 边界、确定性最小距离）。
   - `DrawingNodeDrag` 草稿增量测试：D134d 增量投影（单锚 & 多锚）、D137 `.real` 夹取、P4.1 1.5pt 死区与 OHLC 吸附、确认不走 `.horizontal` `grabPoint.x` 分支。
   - `PolylineDraftNodeDragRouterTests` / `PolylineDraftRouterTests`：`.append` 与 `.move` 混合回退/前进、零净位移与 `.cancelled` 不压栈不清空 redo、回退至 0 锚保留 Q4、轻点既有节点仅移 `◎` 不叠点、完成后主撤销栈仅增加 1 条 `Polyline`、`discardPendingAnchors()` 清理残余拖动且绝不误写 `engine.drawings`。
   - `RenderStateBuilder` & `DrawingLoupeIntegrationTests` & `KLineView+Drawing` 渲染测试：`.polylineDraftAnchor` 拖动预览零写回 `DrawingSession`、无拖/点默认 `◎` 仍落最新锚回归测试、单锚/多锚 `DrawingLoupeLayout.buildPendingPolylineState` 与 `◎` 同步。
   - 既有源码门禁：`NodeDragSourceGuardTests`（含 G13 同步验证）、`DrawingSessionSourceGuardTests`、全部现有 tests。
2. **全量必过命令**：
   - `cd ios/Contracts && swift test`
   - Mac Catalyst `xcodebuild test` + `bash .github/scripts/catalyst-gate.sh` + `bash .github/scripts/catalyst-gate.test.sh`
   - iOS App Build（`xcodebuild build`）
   - `./scripts/quality-check.sh --swift`
