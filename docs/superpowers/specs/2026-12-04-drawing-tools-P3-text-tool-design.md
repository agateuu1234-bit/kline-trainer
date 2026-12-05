# K-Line Trainer · iOS 画线工具 P3（文字标注 `TextTool` 与输入交互）设计 Spec

- **日期**：2026-12-04
- **分支 / 基线**：`feat/drawing-p3-text-tool`（基于 `origin/main` = `3c13ecea`，已含 P2b 与 PR #239 顶边触摸容差修复）
- **治理与工作流**：遵循仓库根 [README.md](../../../README.md) 现行规范（全局 `~/.gemini/config/GEMINI.md`、`Workflow Routing V1.0.0`、`Review Routing V1.8.1`、`engineering-quality`、`Superpowers`）；历史 spec 中 `codex-attest.sh`、`SIGNOFF`、`AGENTS.md`、`CLAUDE.md` 等已在 PR #214 退役，不适用本阶段。按 `Workflow Routing V1.0.0` 分级为 **W3 — Full**（细节对齐 → Spec + L2 Spec Review → 用户确认 Spec → 实施 Plan + Plan Review → TDD 实施 → 全量验证门禁 → Pre-PR Review）。
- **上游权威参考**：
  - 母 Spec：[2026-07-04-drawing-tools-expansion-design.md](2026-07-04-drawing-tools-expansion-design.md)（§5.10 三种形式、§6 尾巴节点、§7 选中/锁定/撤销、§8 键盘防遮挡输入方案、§11 复盘只读、D11、D19、D22）
  - 可视化定稿：[2026-07-03-drawing-tools-expansion.html](../mockups/2026-07-03-drawing-tools-expansion.html)（文字标注气泡/尾巴/底部输入框/文字专属样式面板）
  - 前置分片参考：[2026-12-03-drawing-tools-P2b-cycle-fib-timeruler-design.md](2026-12-03-drawing-tools-P2b-cycle-fib-timeruler-design.md)（D175–D183）
- **契约与 Catalyst 基线**：
  - `Models.CONTRACT_VERSION = "1.17"`、`PRAGMA user_version = 8`（**零迁移、零 bump、零持久化结构修改**）
  - `origin/main` 基线：`.github/scripts/catalyst-total-baseline.txt = 2244`、`.github/scripts/catalyst-uikit-baseline.txt = 136` 行（实施阶段按新增测试同步刷新，并通过 `catalyst-gate.test.sh`）

---

## §0 概览、已核实代码库事实与用户确认决策

### 0.1 已核实代码库事实

1. **持久化模型已就位（`Models.swift:37-49, 242-374`、`DrawingEnums.swift:22-41`）**：
   - `DrawingObject` 已含 `text: String`、`fontSize: Int`、`textColorToken: DrawingColorToken`、`textForm: TextForm`（`.borderTransparent` / `.borderFilled` / `.plain`）、`tailAnchor: DrawingAnchor?`，且 `Codable` 已带 `decodeIfPresent` 版本容错解码。
   - `RecordRepositoryImpl` 与 `ReviewArchiveRepository`（`ReviewNetChange`）已覆盖上述全部字段往返编码与净改动比对。
   - `DrawingDefaultStyle`（`DrawingEnums.swift:34-41`）已绑定 `pending_training` / `pending_replay` 的 `drawing_default_style` 列（`DrawingDefaultStyleColumn.swift`），增删字段会触发契约/迁移变更 → **文字默认样式绝不加入 `DrawingDefaultStyle`**。
2. **工具枚举与门控现状**：
   - `DrawingToolType.implemented` 当前为 10 个（含 P2b `.cycle` / `.fib` / `.timeRuler`）；11 目标工具中仅剩 `.text` 未启用（另有历史兼容 `case ray, time`）。
   - `DrawingToolRegistry.tools`、`DrawingStyleAvailability.styleRules` 均以 10 工具为准；约 10 处既有测试当前借用 `.text` 作为“未实现/表外工具桩”。
3. **关键源码守卫不变量**：
   - `DrawingAutoSelectSourceGuardTests`：钉死 `setCommittedSelection(id:`、`setSelection(id:`、`routeAndSelect(`、`routeDrawingCommit(`、`commitPending(` 在 `Sources/` 中**各恰好 1 处调用点**，且全部收敛在 `DrawingEditRouter.swift`。
   - `DrawingUndoSourceGuardTests`：U-G4 穷尽分类 `TrainingEngine.swift` 全部 `drawings` 写入点（当前 13 处）；U-G5 钉死 `performDrawingAction` 调用点与签名紧邻约束（当前仅 1 处）。
   - `NodeDragSourceGuardTests`：G10 要求 `RenderStateBuilder.applyNodeDragOverride` 零写入；G14 要求 `DrawingEditRouter.swift` 中全部引擎写入函数与 `...Enabled` 谓词集合相等且全含 `nodeDragInFlight(`；G15 要求 `nodeDragOwner =` 全文件仅 2 处（`beginNodeDrag` / `endNodeDrag`）且与 `nodeDragPayload` 成对赋值。
   - `DrawingSessionSourceGuardTests`：禁止 `DrawingSession.swift` 新增 `public func`（全 mutator 必须 `internal`）；要求 `ChartContainerView.rebuildRenderState` 在 `guard bounds.width > 0` 之前读取全部渲染观测属性；要求 `commitPending` 过 `withStyle` 与 `routeDrawingCommit` 原子透传。
   - `DrawingStylePanelSourceGuardTests` & `DrawingInteractionUISourceGuardTests`：钉死 `DrawingStylePanel.swift` 零 `.padding(`、单 `.contentShape(Rectangle())` 领先于 `.onTapGesture {}`、2 处 `DrawingTypeOverlay(...)` 传参、`stylePanelWillBeVisible` 精确合取表达式，以及 `TrainingView` 生命周期 `.onChange` 全走 `syncPanelShields()`。

### 0.2 用户已确认交互与视觉决策（全 6 项按推荐拍板）

| 决策项 | 用户确认结论 |
|---|---|
| **Q1 空文本失焦/清空处置** | 新建 `.text` 失焦/提交时若内容（trim 后）为空/纯空白 → **取消创建**（不落库、不入撤销栈、不留空气泡）；对已定稿气泡再次单击重新编辑并清空所有文字后失焦 → **恢复原文字**（不静默删除；删气泡统一走底栏 🗑 二次确认框）。 |
| **Q2 单行输入 vs 气泡换行** | 输入框采用**单行 `TextField`**，键盘确认键设 `.submitLabel(.done)`（「完成」）：按完成收起键盘并将输入框下落紧贴底栏保留文字（对齐 §8 步骤 3）。气泡本体支持按最大宽度自动软换行（`min(max(frame.width * 0.65, 60), 220)`），并兼容粘贴含 `\n` 的多行文本，同时做最大行数/高度上限裁剪（`<= 5` 行且 `<= 45%` 主图高）以防异常文本遮屏。 |
| **Q3 默认创建参数与暗黑模式反色** | 本局新建 `.text` 默认：**形式 ① `.borderTransparent`**（带框有尾巴；注意 `DrawingObject.init` 既有默认值为 `.plain`，新建须显式取会话 `.borderTransparent`）、**字号 `14pt`**、**字色 `.orange`**；样式面板字号滑块范围 `10...28pt`（渲染与持久化容错仍统一过 `DrawingLabelLayout.sanitizedFontSize` 的 `8...48pt`）。颜色采用与 `DrawingStyleParams` 一致的 **7 彩 + 1 自适应线色（`.black` canonical）**；其中形式 ② `.borderFilled` 在 7 彩色上用纯白字，在自适应 `.black`/`.white` 上按昼夜反色（日间黑底白字、夜间白底黑字）。 |
| **Q4 气泡拖移 vs 尾巴拖动边界** | 仅当 `.text` **已被选中**、**未锁定**且**未处于输入编辑条激活态（`!isTextEditingActive`）**时接管单指拖拽；未选中或空白处拖拽完整保留 D10/D32 图表平移与周期切换。带框形式且尾巴点存在时，命中优先级：**尾巴尖节点（半径 `11pt`）> 气泡本体**。拖尾巴仅移动 `tailAnchor`（360° 自由拖动）；拖气泡本体（或 `.plain` 文本区）时 `anchors[0]` 与 `tailAnchor`（若非空）**同步等量平移**。输入框打开期间点击图表任意处优先触发定稿/取消输入（不落第二个气泡），提交后保持该气泡选中态，用户可紧接着直接拖尾巴或移气泡。 |
| **Q5 文字样式面板与输入防遮挡** | 复用现有常驻 `DrawingStylePanel`：当作用域工具 `panelToolType == .text` 时参数区切换为文字专属控件（字号滑块 + 7+1 色块 + ①②③ 形式卡片，无「标注」行）；输入条激活（`isTextEditingActive == true`）期间自动隐藏常驻样式面板以免互相遮挡（点底栏 ①「类型」可随时提交当前输入并展开样式面板）。文字工具本局默认样式独立保存在 `DrawingSession` 内存中，不改持久化 `DrawingDefaultStyle`。 |
| **Q6 复盘模式边界（D19）** | 正常训练与 Replay 完整启用 P3 落点、输入、编辑、样式与拖拽；复盘模式（`.review`）保持既有 `.text` 标注准确只读渲染，不开放选中/编辑/隐藏/删除等复盘专属控件（严格留待 P5）。 |

---

## §1 详细设计（D184–D190）

### D184 · 工具注册、样式矩阵与 D11 尾巴节点模型

1. **`Models.swift`（只扩 `implemented`，不动版本号）**：
   - `DrawingToolType.implemented` 从 10 扩为 **11 个**：
     `[.horizontal, .trend, .channel, .rect, .polyline, .golden, .wave, .cycle, .fib, .timeRuler, .text]`。
   - `CONTRACT_VERSION` 保持 `"1.17"`；`DrawingToolType` 剩余仅历史占位 `.ray`、`.time`。
2. **`DrawingToolRegistry.swift`**：
   - `DrawingToolRegistry.tools` 新增 `.text: TextTool()`（共 11 工具）。
3. **`DrawingStyleAvailability.swift`（`styleRules` 扩至 11 键，保持 6 处 `styleRules[` 查表点不变）**：
   - 新增 `.text` 规则：
     `renderableLineSubType: { _ in true }`（持久化向后兼容），
     `uiLineSubTypeEnabled: { _ in false }`，
     `labelModeEnabled: { _, _ in false }`，
     `defaultLineSubType: .straight`。
   - `isEditableToolType(.text)` 自动返回 `true`；不新增任何未约定 `styleRules[` 查表点，完全满足 `DrawingToolStyleMatrixGuardTests`（T2 / T2b）。
4. **`DrawingNodeGeometry.swift` 完备节点分区与 D11 独立 `tailAnchor` 投影**：
   - 新增常量 `public static let textTailNodeIndex = 0`。
   - `toolsWithNodes` 从 8 扩至 **9 个**（加入 `.text`）；`toolsWithoutNodes` 维持 `[.cycle, .fib]`（2 个），并集恒等于 `DrawingToolType.implemented`（11 个）。
   - **D11 存储与越界红线**：`marks(for:mapper:isVisible:maxAnchors:)` 对 `drawing.toolType == .text` 走显式早分流分支（同步更新 `DrawingNodeGeometry.swift:39-40` 文件头/不变量注释，显式登记 `.text` 的 D11 `tailAnchor` 例外分支）：
     - **严禁**读取 `drawing.anchors[1]`，也**绝不**将 `drawing.anchors[0]`（气泡本体位置）投影成小圆点节点；
     - 若 `!isVisible` 或 `drawing.textForm == .plain` 或 `drawing.tailAnchor == nil` → 返回 `[]`；
     - 否则仅对 `tail = drawing.tailAnchor!` 执行与主锚点完全一致的安全投影（`priceToY` 有限性与上下界检查、`subtractingReportingOverflow` 溢出转 `.proxy`、`indexToX` 有限性与左右越界转 `.proxy`，否则 `.real(index: textTailNodeIndex, at: ...)`）。
   - `hitTestNode` 无需改逻辑，直接消费 `marks` 产出的 `.real`，严格保证 D131「命中集合 ≡ 渲染集合」（`.plain` 或 `tailAnchor == nil` 或尾巴出屏为 `.proxy` 时均不可命中）。

---

### D185 · `TextTool` 纯跨平台排版（CoreText）、360° 无缝气泡路径与三种形式渲染

- **文件**：`ios/Contracts/Sources/KlineTrainerContracts/Drawing/TextTool.swift`
- **跨平台单点真相**：仅 `import Foundation`、`import CoreGraphics`、`import CoreText`（**零 `#if canImport(UIKit)`**；`Package.swift` 已声明 `platforms: [.iOS(.v17), .macOS(.v14)]`，CoreText 在 macOS host 与 iOS/Catalyst 均原生可用）。文本测量、换行、宽高限制、气泡/尾巴几何、渲染与 `hitTest` 全部由 `TextTool.visibleGeometry(drawing:mapper:allowEmptyPlaceholder:)` 单一纯函数驱动（默认 `allowEmptyPlaceholder = false`），macOS `swift test` 与真机共享 100% 同一份坐标数学。
- **基础契约**：`type = .text`，`requiredAnchors = 1...1`（`anchors[0]` 为气泡锚），`triggersLoupeOnDrag = false`（显式暴露，预留 P4）。
- **文字规范与防损坏保护**：
  1. **字号先行夹取**：任何字体构造与 `CTFramesetter` 排版之前**必须先调** `DrawingLabelLayout.sanitizedFontSize(drawing.fontSize)`（`8...48pt`），防止持久化损坏值导致 CoreText 卡死/崩溃。
  2. **空文本判定**：
     - 对普通已定稿持久化对象（`!allowEmptyPlaceholder && drawing.id != DrawingSession.textDraftPreviewID`）：若 `drawing.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty`，则 `visibleGeometry` 直接 **fail-closed 返回 `nil`**（不渲染、不可命中）。
     - 对实时创建/重编辑预览态（`drawing.id == DrawingSession.textDraftPreviewID` **或**由渲染层对当前正在 `.editing(let drawingID, _)` 的目标对象显式传入 `allowEmptyPlaceholder: true`）：当用户尚未输入或清空重输期间，`visibleGeometry` 使用半透明占位文案 `"输入标注..."` 保持气泡轮廓与尾巴节点（若有）持续可见，避免编辑中途视觉丢失落点；一旦失焦或取消重编辑，`.editing` 空文本仍按 Q1 原样回退旧文案（`.creating` 空文本则取消创建）。
  3. **最大宽度与多行上限**：
     - 主图有效最小尺寸门：`guard frame.width >= 24, frame.height >= 16, mapper.viewport.geometry.candleStep > 0 else { return nil }`。
     - 气泡内容最大宽度：`maxBubbleWidth = min(max(frame.width * 0.65, 60), 220)`。
     - 内边距：带框形式（`.borderTransparent` / `.borderFilled`）`hPad = 10, vPad = 6, cornerRadius = 7`；纯字形式（`.plain`）`hPad = 4, vPad = 2, cornerRadius = 4`。
     - 用 `CTFramesetterCreateWithAttributedString`（含系统字体、允许自动软换行 + 保留粘贴 `\n`）先按 `maxTextWidth = maxBubbleWidth - 2 * hPad` 排布：
       - 行高基准：`lineH = ceil(fontSize * 1.4)`，最大允许高度 `maxTextHeight = min(frame.height * 0.45, lineH * 5)`；
       - 通过 `CTFramesetterSuggestFrameSizeWithConstraints` 计算实际文本包围盒（`textWidth` 取所有可见行实际最大行宽并夹于 `[20, maxTextWidth]`，`textHeight` 夹于 `[lineH, maxTextHeight]`），溢出部分在绘制阶段以 `CTFrameDraw` 自然裁切到 `maxTextHeight`，确保长文本/损坏文本绝不遮满全屏。
- **锚点投影与可视性判定**：
  - 校验 `anchors.count >= 1`、`anchors[0].price.isFinite`，`anchorY = mapper.priceToY(anchors[0].price)` 有限；
  - 对 `anchors[0].candleIndex` 先检查 `subtractingReportingOverflow(mapper.viewport.startIndex)`（防 `Int.min`/`Int.max` trap），再计算 `anchorX = mapper.indexToX(anchors[0].candleIndex)` 且有限；
  - 气泡矩形以 `(anchorX, anchorY)` 为中心：`bubbleRect = CGRect(x: round(anchorX - bubbleW / 2), y: round(anchorY - bubbleH / 2), width: bubbleW, height: bubbleH)`；
  - 若带框形式（`.borderTransparent` / `.borderFilled`）且 `drawing.tailAnchor` 存在并可安全投影出有限屏幕点 `tailPoint`（同样做 `isFinite` + `subtractingReportingOverflow` 校验），记录 `tailPoint: CGPoint?`；否则 `tailPoint = nil`。
  - **可见性**：`bubbleRect.intersects(frame)` 为 `true`，或者带有效 `tailPoint` 时锚中心与 `tailPoint` 连线与 `frame` 相交；否则 fail-closed 返回 `nil`。
- **确定性默认尾巴偏移（D11）**：
  - 提供纯函数 `nonisolated public static func defaultTailAnchor(from anchor: DrawingAnchor, mapper: CoordinateMapper) -> DrawingAnchor`：
    - 屏幕基准偏移：`dx = +28pt`（若 `anchorX + dx > frame.maxX - 8` 则自动翻向左 `-28pt`），`dy = +34pt`（若 `anchorY + dy > frame.maxY - 8` 则自动翻向上 `-34pt`）；
    - 目标屏幕点 `(targetX, targetY)` 钳位于 `[frame.minX + 6, frame.maxX - 6] × [frame.minY + 6, frame.maxY - 6]`（若帧极窄则退回中心夹取）；
    - 使用 `mapper.xToIndex(targetX)`（`CoordinateMapper.xToIndex(_:)` 已直接返回 `Int`）与 `mapper.yToPrice(targetY)` 反算为同周期 `DrawingAnchor(period: anchor.period, candleIndex: ..., price: ...)`（确保刚落点时尾巴尖节点 100% 落为 `.real` 且不与气泡中心重合）。
- **360° 无缝气泡+尾巴闭合路径**：
  - 仅当 `textForm != .plain` 且 `tailPoint != nil` 且 `!bubbleRect.insetBy(dx: -4, dy: -4).contains(tailPoint!)` 时生成无缝合体路径：
    1. 从 `bubbleCenter` 向 `tailPoint` 发射射线，求其与 `bubbleRect` 边界的交点 `edgeHit` 及所处边（上 / 下 / 左 / 右）；
    2. 依据所处边将该边上与圆角半径 `r` 保持安全的直线区段范围内（`[min + r, max - r]`）确定尾巴根部两侧基点 `baseA, baseB`（半宽 `halfBase = min(6.0, max(2.0, straightSpan * 0.25))`）；
    3. 按顺时针构建**单一闭合 `CGMutablePath`**：气泡四边圆角弧线在命中边处平滑分叉出 `baseA -> tailPoint -> baseB` 后接回原边圆角（内部零接缝，描边连续无穿插）。
  - **退化保护**：当用户把尾巴尖拖入气泡本体 `bubbleRect.insetBy(dx: -4, dy: -4)` 内部时，仅绘制圆角矩形 `bubbleRect`（不产生自交畸形尖刺），但 `DrawingNodeGeometry` 仍在 `tailPoint` 处继续绘制可拖拽尾巴节点，用户随时可将其拖出气泡。
- **三种形式渲染视觉规范（D108：禁用蓝线选中反馈）**：
  - 基础色彩：`let baseRGBA = DrawingColorResolver.resolve(drawing.textColorToken, scheme: scheme)`。
  - **形式 ① `.borderTransparent`**：透明底、描边宽 `1.5pt`（颜色 `baseRGBA`）、文字颜色 `baseRGBA`；选中时在气泡（含尾巴）外围先叠加一层同色柔光晕圈（`lineWidth: 4.5pt, alpha: 0.22`）。
  - **形式 ② `.borderFilled`**：填充 `baseRGBA`、描边宽 `1.2pt`（颜色 `baseRGBA`）、文字颜色走纯函数 `TextTool.filledForegroundRGBA(token: drawing.textColorToken, scheme: scheme)`（7 彩色恒取纯白 `(1,1,1,1)`；自适应 `.black`/`.white` 按 `scheme` 反色——日间白字、夜间黑字，保证对比度）；选中时叠加同色柔光晕圈（`lineWidth: 4.5pt, alpha: 0.22`）。
  - **形式 ③ `.plain`**：无边框、无填充、**不渲染尾巴**、文字颜色 `baseRGBA`；选中时在 `bubbleRect` 周围绘制轻量同色虚线外框（`cornerRadius: 4, lineWidth: 1.0, dash: [3, 2], alpha: 0.55`），使用户清楚辨识已选中可整体拖动（D108 例外，不染蓝）。
  - **CoreText 坐标系翻转**：`render(ctx:...)` 内保存 `ctx.saveGState()`，裁剪到 `mainChartFrame` 后，先以气泡+尾巴路径描边/填充，再对 `textRect` 做局部平移与 `ctx.scaleBy(x: 1, y: -1)` 翻转并设置 `CTFrame` 坐标矩阵正立绘制文字，避免 UIKit y-down 坐标系文字倒置。
- **单点命中与可见性委托（D131）**：
  - `TextTool.hitTestBody(drawing:point:mapper:) -> Bool`：要求 `visibleGeometry` 非空且 `point` 落在 `bubbleRect.insetBy(dx: -6, dy: -6)` 且在 `mainChartFrame.insetBy(dx: -11, dy: -11)` 内。
  - `TextTool.hitTestTail(drawing:point:mapper:) -> Bool`：仅在 `textForm != .plain` 且存在外伸尾巴三角 `(baseA, tailPoint, baseB)` 时判定点是否在三角形内部或距三边任一线段 `<= 10pt`。
  - `hitTest(point:mapper:drawing:) -> Bool`：直接返回 `hitTestBody || hitTestTail`（与渲染同源单一真相）。
  - `isVisible(drawing:mapper:) -> Bool`：显式委托 `TextTool.visibleGeometry(drawing: drawing, mapper: mapper, allowEmptyPlaceholder: false) != nil`，确保可见门与渲染/命中共享 100% 单一真相。

---

### D186 · 文字本局默认样式、11 工具类型行与专属文字样式面板

1. **内存级 `DrawingTextDefaultStyle`（不动持久化 `DrawingDefaultStyle`）**：
   - 在 `DrawingEnums.swift`（或 `DrawingSession.swift`）新增值类型：
     ```swift
     public struct DrawingTextDefaultStyle: Equatable, Sendable {
         public var fontSize: Int = 14
         public var textColorToken: DrawingColorToken = .orange
         public var textForm: TextForm = .borderTransparent
         public static let uiFontSizeRange: ClosedRange<Int> = 10...28
         public init(fontSize: Int = 14, textColorToken: DrawingColorToken = .orange, textForm: TextForm = .borderTransparent)
     }
     ```
   - `DrawingSession` 新增只读公开状态 `public private(set) var textDefaultStyle = DrawingTextDefaultStyle()` 及 `internal func setTextDefaultStyle(_ style: DrawingTextDefaultStyle)`（不增 `public func`，守卫 `DrawingSessionSourceGuardTests`）。
   - `DrawingUndoEntry` 新增尾参默认值 `textDefaultDelta: DrawingTextDefaultStyleDelta? = nil`（含 `before` / `after`）；`TrainingEngine` 侧联动：
     - `DrawingActionScope` 快照 `textDefaultBefore: DrawingTextDefaultStyle`；
     - `performDrawingAction` 在 `scope.delta == nil` 且 `textDefaultChanged` 时清掉栈顶残留 `drawingUndoEntry?.textDefaultDelta = nil`（镜像 `:1682-1684`），在 `scope.delta != nil` 时构造 `DrawingUndoEntry(..., textDefaultDelta: textDefaultChanged ? DrawingTextDefaultStyleDelta(before: scope.textDefaultBefore, after: textAfter) : nil)`；
     - `applyUndoEntry` 在 `:1782-1785` `entry.defaultDelta` 回放后紧接回放：`if let td = entry.textDefaultDelta { drawingSession.setTextDefaultStyle(direction == .undo ? td.before : td.after) }`，保证画线态改文字样式（本局默认 + 选中气泡）成对撤销/重做。
2. **`DrawingTypeOverlay.swift`（11 工具 6+5 紧凑两行）**：
   - `row1Tools`：`[.horizontal, .trend, .channel, .rect, .polyline, .golden]`（6 个）。
   - `row2Tools`：`[.wave, .cycle, .fib, .timeRuler, .text]`（5 个）+ `Spacer()` + `⇅`（`32×32pt`）。
     - Row 2 内容宽：`5 × 38 + 4 × 8 + 32 = 254pt`（加外边距 `20pt` = `274pt` < Row 1 的 `288pt` ≤ `374pt`），两行总高保持 `78pt <= 86pt`。
   - 新增 `.text` 图标（纯对话标注气泡轮廓，内部不绘制字母 `T`，匹配 HTML mockup `#ic-annotate` 的 SVG 路径）与 `.accessibilityLabel("标注")`。
3. **文字专属样式参数视图 `DrawingTextStyleParams.swift`（UIKit-gated）**：
   - 位置：`ios/Contracts/Sources/KlineTrainerContracts/UI/DrawingTextStyleParams.swift`。
   - 保持与 `DrawingStyleParams` 相同的“零本地 `@State` 镜像 + 纯转发变更意图 `onChange: (@escaping (inout DrawingTextDefaultStyle) -> Void) -> Void` + 禁用仅降饱和不写解释字”规范。
   - **3 组控件**（精确对照母 spec §5.10 / mockup 文字样式面板，**不含**「线型 / 线样式 / 粗细 / 标注」行）：
     1. **字号**：横向行，左侧标签 `"字号"`，`Slider`（绑定瞬时转换的 `Double` getter/setter 经 `onChange { $0.fontSize = Int(val.rounded()) }` 写回，step `1`，范围 `10...28`）+ 右侧等宽数值读数 `"\(clampedSize)"`（视觉对齐 mockup；同时支持拖动期间不产生冗余 `.replaced` 或在路由侧走 `performDrawingAction`）。
        - *防抖/撤销栈细节*：`Slider` 的 `onEditingChanged`（或 `Binding` set）直接通过 `onTextStyleChange` 更新，但考虑到 SwiftUI `Slider` 连续拖滑触发多次 set，`DrawingTextStyleParams` 额外支持步进 `−` / `+` 微调或直接在每次值变化调用路由时，`DrawingUndoEntry` 保持深度 1（D25：最新状态覆盖栈顶 `after`，与原 `DrawingDefaultStyle` 行为一致；如用户期望连拖只算一步，可将 `Slider` 值变化先写 `DrawingTextStyleParams` 的临时拖动偏移仅在抬手写库？**注意**：D49 禁止视图层本地 `@State` 镜像且要实时在图上预览气泡字号！为兼顾「实时预览 + 零本地持久镜像 + 滑一下别把上一次别的线的撤销挤成中间字号」，方案：采用离散步进/分段或 `Slider(..., step: 1)` 按整数 pt 触发写回——`10...28` 共 19 档，在单条气泡修改时每次跳一档即所见即所得，完全满足 D25 深度 1 栈与 `drawingsRevision` autosave 契约，且无需引入额外状态镜像）。
     2. **颜色**：与 `DrawingStyleParams` 相同的 7 彩（`.red, .orange, .yellow, .green, .cyan, .blue, .purple`）+ 1 自适应线色（`.black` canonical，若已持久化对象带历史 `.white` 也视作选中线色格）。
     3. **形式**：3 张可视预览卡片并排（① `.borderTransparent`：同色字 `A` + 同色边框 + 透明底；② `.borderFilled`：同色填充 + 自适应反色字 `A`；③ `.plain`：无框纯色 `A`），辅助标签分别为 `"边框透明字"` / `"填充反色字"` / `"无框纯色字"`。
4. **`DrawingStylePanel.swift` 参数区双态切换（严守 `DrawingStylePanelSourceGuardTests`）**：
   - 新增参数：`let textStyle: DrawingTextDefaultStyle = DrawingTextDefaultStyle()`、`let onTextStyleChange: (@escaping (inout DrawingTextDefaultStyle) -> Void) -> Void = { _ in }`。
   - 抽取 `private var paramsContent: some View`：
     - `if toolType == .text { DrawingTextStyleParams(style: textStyle, enabled: styleEnabled, scheme: scheme, onChange: onTextStyleChange) }`
     - `else { DrawingStyleParams(style: style, enabled: styleEnabled, toolType: toolType, scheme: scheme, onChange: onStyleChange) }`
   - `.top` / `.bottom` 仍只镜像「`DrawingTypeOverlay` ↔ `paramsContent`」两大块，保留文件内零 `.padding(`、唯一 `.contentShape(Rectangle())` 先于 `.onTapGesture {}`、以及两处精确签名的 `DrawingTypeOverlay(...)`。
   - 为保持既有 `DrawingStylePanelSourceGuardTests.mirrorFlipsOnlyTwoBlocks` 断言通过（要求出现 `DrawingStyleParams(style: style, enabled: styleEnabled, toolType: toolType,`），将该串原样保留在 `paramsContent` 的 `else` 分支内。
5. **`DrawingEditRouter` 文字样式派生与路由（严守 D11 / D49 / D86）**：
   - 新增 `static func panelTextStyle(engine: TrainingEngine) -> DrawingTextDefaultStyle`：
     - 若 `session.mode == .select`，`uniqueSelected(engine:)` 为 `.text` → 返回 `DrawingTextDefaultStyle(fontSize: d.fontSize, textColorToken: d.textColorToken, textForm: d.textForm)`；否则返回 `session.textDefaultStyle`。
   - 新增 `static func applyPanelTextStyleMutation(_ mutate: (inout DrawingTextDefaultStyle) -> Void, engine: TrainingEngine)`：
     - **函数体紧跟签名之后整块包入** `engine.performDrawingAction { guard !nodeDragInFlight(engine: engine) else { return } ... }`（完全镜像 `applyPanelStyleMutation`）：
       - `.draw` 态：修改 `session.textDefaultStyle`，若当前存在自动选中的 `.text` 气泡，再 best-effort 调 `applyTextStyle(l, engine: engine)`；
       - `.select` + 选中 `.text`：仅修改该气泡对象，不回写 `session.textDefaultStyle`；
       - `.select` + 无选中（或非 `.text` 不应出现，防御处理）：修改 `session.textDefaultStyle`。
   - **D11 / §5.10 形式切换 `tailAnchor` 规则与口径说明**（在 `applyTextStyle(_:engine:)` 内先算后传引擎）：
     - *母 Spec 口径澄清*：母 Spec `§5.10` 第 200 行同时提及切 `.plain` 置 `nil` 与同一段落内紧随其后的「切到③保留数据……切回 ①② 复用原 `tailAnchor`」，而 D11 强制要求独立可空存储与全路径判空保护。P3 统一按 §5.10 第 200 行复用原则与 D11 执行（保留 `tailAnchor` 非空历史坐标并在切回 ①/② 时复用），由渲染、`hitTest` 与 `DrawingNodeGeometry` 通过 `textForm != .plain` 统一门控。
     - 函数体首段显式包含 `guard !nodeDragInFlight(engine: engine) else { return }`（满足 `NodeDragSourceGuardTests` G14 源码字面量门禁）；随后过 `canEditStyle(engine: engine)`、取 `old`（须 `old.toolType == .text`）与 `mapper = session.viewportMapper(for: panel)`；
     - 计算 `nextTail: DrawingAnchor?`：
       - 若 `next.textForm == .plain` → **`nextTail = old.tailAnchor`**（完整保留历史尾巴坐标，仅不渲染/不命中/不生成节点）；
       - 若 `next.textForm != .plain`（① 或 ②）→ 若 `old.tailAnchor != nil` 则沿用 `old.tailAnchor`；仅当 `old.tailAnchor == nil` 时，用 `TextTool.defaultTailAnchor(from: old.anchors[0], mapper: mapper)` 初始化默认偏移；
     - 构造候选对象并用 `TextTool().isVisible(drawing: candidate, mapper: mapper)` 预检可见后，调用 `engine.updateDrawingTextStyle(id: old.id, fontSize: next.fontSize, textColorToken: next.textColorToken, textForm: next.textForm, tailAnchor: nextTail)`。

---

### D187 · 引擎原子文字写入接口（遵守 U-G4 / U-G5 / D80）

在 `TrainingEngine.swift` 新增 3 个 `internal` 写入方法，均严守引擎 6 道门（⓪ `flow.mode != .review`、① `!id.isEmpty` 且 `drawings` 全局唯一、② `!old.locked`、②b `old.toolType == .text && DrawingStyleAvailability.isEditableToolType(.text)`、③ `!loadedDrawingsLossy.hasKnownFutureEnumValues && !loadedDrawingsLossy.hasKnownFutureFields`）、D80 `updated != old` 零副作用短路、`recordDrawingUndoDelta(.replaced(before: old, after: updated, at: i))` 与 `drawingsRevision += 1`（全不用 `performDrawingAction`）：

1. **`updateDrawingText(id: DrawingID, text: String) -> Bool`**：
   - 额外守卫：`guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }`（绝不落空文本）。
   - 仅更新 `text`，其余字段（含 `tailAnchor`、`fontSize` 等）原样保留。
2. **`updateDrawingTextStyle(id: DrawingID, fontSize: Int, textColorToken: DrawingColorToken, textForm: TextForm, tailAnchor: DrawingAnchor?) -> Bool`**：
   - 额外守卫：
     - 条件字号值域（同 `DrawingObjectStyleEdit` 对 `thickness` 的 D61 原则）：`guard DrawingLabelLayout.supportedFontSizes.contains(fontSize) || fontSize == old.fontSize else { return false }`（防止新写入越界字号，同时放行带回历史越界值的颜色/形式修改）；
     - 若 `let tail = tailAnchor`：`guard tail.period == old.period, tail.price.isFinite else { return false }`（D29 同周期 + 有限性门）。
   - 同步更新 `fontSize`、`textColorToken`、`colorToken: textColorToken`、`textForm`、`tailAnchor`。
3. **`updateDrawingTextGeometry(id: DrawingID, anchor: DrawingAnchor, tailAnchor: DrawingAnchor?) -> Bool`**：
   - 额外守卫：
     - `guard !old.anchors.isEmpty, anchor.period == old.period, anchor.price.isFinite else { return false }`
     - 若 `let tail = tailAnchor`：`guard tail.period == old.period, tail.price.isFinite else { return false }`
   - 仅替换 `anchors[0] = anchor`（保留 `anchors` 数组结构长度不变，绝不向 `anchors[1]` 写尾巴）与 `tailAnchor: tailAnchor`。

---

### D188 · 尾巴 360° 拖动与气泡整体平移

1. **`DrawingSession` 拖动载荷扩展（保 G15 仅 2 处 `nodeDragOwner =`）**：
   - `NodeDragMode` 新增 `.textTail`、`.textTranslate`。
   - `NodeDragPayload` 新增 `.textGeometry(anchor: DrawingAnchor, tailAnchor: DrawingAnchor?)`（只读计算属性 `nodeDragCurrent` 对 `.textGeometry(let anchor, _)` 返回 `anchor`）。
2. **前置门与候选优先级（`DrawingEditRouter` & `ChartContainerView`）**：
   - `DrawingEditRouter.nodeDragPreconditions(engine:panel:point:)` 增加条件 `guard !session.isTextEditingActive else { return false }`（输入编辑条打开期间不触发拖移，先点屏收起/定稿后再拖）。
   - `ChartContainerView.captureNodeDragCandidate(at:)` 当选中工具为 `.text` 时，按 **Q4 优先级**探测：
     1. 先查 `DrawingNodeGeometry.hitTestNode(...)`（`11pt` 尾巴尖节点，仅 `.borderTransparent`/`.borderFilled` 且尾巴 `.real` 时命中）→ `.textTail`（`anchorIndex: DrawingNodeGeometry.textTailNodeIndex`）；
     2. 否则查 `TextTool.hitTestBody(drawing: drawing, point: point, mapper: mapper)` → `.textTranslate`（`anchorIndex: 0`）；
     3. 均未命中 → `nodeDragCandidate = nil`（放行给 D10/D32 普通单指图表平移或竖向切周期）。
   - **严禁**在 `ChartContainerView.swift` 引入 `DrawingHitTester`（遵守 `NodeDragSourceGuardTests` G2）。
3. **纯拖动几何求解（`DrawingNodeDrag.computePayload`）**：
   - **`.textTail`**：
     - 校验 `drawing.toolType == .text && drawing.textForm != .plain`、`let oldTail = drawing.tailAnchor`、`!drawing.anchors.isEmpty`；
     - 通过 `anchorDelta(translation:mapper:)` 计算位移，在 `oldTail` 上叠加 `(delta.index, delta.price)`（溢出按 `Int.max/Int.min`）；
     - 以 `DrawingNodeGeometry.marks` 中产出的尾巴为 `.real` 作为唯一后置条件进行**幂等投影夹取**（重用既有 `clampPrice` / `clampIndex` 语义但改用替换 `tailAnchor` 的候选对象验证，允许尾巴围绕气泡 360° 拖动，包括短暂拖入气泡内部时仍合法并保有 `.real` 节点）；
     - 返回 `.textGeometry(anchor: drawing.anchors[0], tailAnchor: clampedTail)`。
   - **`.textTranslate`**：
     - 校验 `drawing.toolType == .text`、`let oldAnchor = drawing.anchors.first`；
     - 计算气泡中心 `oldAnchor` 在 `anchorDelta` 后的候选 `shiftedAnchor`，夹取保证 `anchor` 投影落于可见 `[frame.minX, frame.maxX] × [frame.minY, frame.maxY]` 且 `TextTool().isVisible` 为 `true`（使用与 `draggedAnchor` 相同的“幂等夹取：已合法原样返回，非法才夹回价位与可见 K 线下标”）；
     - **刚体同步平移不变量**：记夹取后的**真实净偏移** `netIdx = clampedAnchor.candleIndex - oldAnchor.candleIndex` 与 `netPrice = clampedAnchor.price - oldAnchor.price`；若 `let oldTail = drawing.tailAnchor`，对 `oldTail` 施加**完全相同**的 `(netIdx, netPrice)`（溢出保护），使尾巴与气泡刚体连动、贴边时绝不单方面变形或脱节；
     - 返回 `.textGeometry(anchor: clampedAnchor, tailAnchor: movedTail)`。
4. **零写入覆盖预览与松手落盘**：
   - `RenderStateBuilder.applyNodeDragOverride`（G10 零写入）：`.textGeometry(let anchor, let tailAnchor)` 替换 `[anchor]` 与 `tailAnchor`（不触碰其他字段）。
   - `ChartContainerView.finalizeAndCommit`：先 `endNodeDrag()`，当 `payload` 为 `.textGeometry(let anchor, let tail)` 时调 `engine.updateDrawingTextGeometry(id: owner.drawingID, anchor: anchor, tailAnchor: tail)` → 一次完整拖动 = 撤销栈恰 1 条 `.replaced`。

---

### D189 · 文字输入与键盘防遮挡状态机（§8 完整闭环 + D19 边界）

1. **`DrawingSession` 纯状态机（host `swift test` 全覆盖，全部 mutator `internal`）**：
   ```swift
   public struct TextEditSession: Equatable, Sendable {
       public enum Kind: Equatable, Sendable {
           case creating(anchor: DrawingAnchor, tailAnchor: DrawingAnchor?, style: DrawingTextDefaultStyle)
           case editing(drawingID: DrawingID, originalText: String)
       }
       public let kind: Kind
       public let panel: PanelId
       public var draftText: String
       public var isKeyboardFocused: Bool
   }
   ```
   - `public static let textDraftPreviewID = "__text_draft_preview__"`
   - `public private(set) var activeTextEdit: TextEditSession?`
   - `public var isTextEditingActive: Bool { activeTextEdit != nil }`
   - 配套 `internal` mutator：
     - `beginTextCreation(panel: PanelId, anchor: DrawingAnchor, tailAnchor: DrawingAnchor?, style: DrawingTextDefaultStyle)`（重置 `isKeyboardFocused = true`，且通过调用 `clearSelection()` 统一清空冲突选中与节点拖动，**不得**直接调用 `endNodeDrag()`，严守 `NodeDragSourceGuardTests` G13 仅 2 处 `endNodeDrag()` 调用点约束）
     - `beginTextEditing(drawing: DrawingObject, panel: PanelId, keyboardFocused: Bool = false)`（仅当 `drawing.toolType == .text && !drawing.locked`）
     - `updateTextDraft(_ text: String)`
     - `setTextKeyboardFocused(_ focused: Bool)`
     - `clearTextEdit()`
     - 会话/模式销毁联动：`deactivate()`、`setMode(_:)`（在进入 `.draw` 或切出 `.select` 时清掉未归属编辑态）、`discardPendingAnchors()` 保证不遗留孤立编辑会话。
2. **实时同步气泡渲染（零磁盘写入）**：
   - `RenderStateBuilder.visibleDrawings(engine:panel:tick:)` 在 `applyNodeDragOverride` 之后追加文字草稿投影：
     - 若 `activeTextEdit` 属于当前 `panel`（`edit.panel == panel`）且周期与面板当前周期一致：
       - `.creating(let anchor, let tailAnchor, let style)`（且 `engine.drawingSession.drawingModeActive`）：追加瞬态预览 `DrawingObject(id: DrawingSession.textDraftPreviewID, toolType: .text, anchors: [anchor], isExtended: false, panelPosition: panel == .upper ? 0 : 1, revealTick: tick, period: anchor.period, colorToken: style.textColorToken, text: edit.draftText, fontSize: style.fontSize, textColorToken: style.textColorToken, textForm: style.textForm, tailAnchor: tailAnchor)`；
       - `.editing(let drawingID, _)`：将该条目的 `text` 原位替换为 `edit.draftText` 以便输入期间实时排版预览；渲染层（`KLineView+Drawing`）判断若 `d.id == editedDrawingID`（来自 `.editing` 态）则向 `TextTool.visibleGeometry` 传 `allowEmptyPlaceholder: true`（清空再输时保持占位轮廓与尾巴可见，不改持久化 `engine.drawings`）。
     - **Q24 / `VisibleDrawingsAnchorIdentityGuardTests` 显式双态例外声明**：同 `nodeDragOwner != nil` 预览覆写机制一致，仅当 `isTextEditingActive` 为 `true` 时允许以下两类瞬态预览偏离 `engine.drawings`：
       1. `.creating(let anchor, let tailAnchor, let style)`（且 `drawingModeActive == true`）：追加 1 条瞬态条目（`id == DrawingSession.textDraftPreviewID`），退出编辑或 `!drawingModeActive` 时立即消失；
       2. `.editing(let drawingID, _)`：对匹配目标条目的 `.text` 字段返回实时 `edit.draftText`（`engine.drawings` 原文与其余全字段均保持不变）。
       除上述两类活跃编辑态预览外，其他全部条目及 `!isTextEditingActive` 态均保持与 `engine.drawings` 严格全等。
   - **渲染订阅锚点（`DrawingSessionSourceGuardTests`）**：`ChartContainerView.Coordinator.rebuildRenderState` 必须在 `guard bounds.width > 0` **之前**显式读取 `engine.drawingSession.activeTextEdit`，确保每次键盘击键实时触发图表重绘。
3. **统一提交 / 取消 / 回退单点（严守 `DrawingAutoSelectSourceGuardTests` G1 / G1b / G2 / G5 / G6）**：
   - **修复 `withStyle` 字色覆盖风险（`DrawingObjectStyleEdit.swift:45` + `DrawingSession.commitPending` + `atomicStyleConstruction`）**：
     - 现状 `DrawingSession.commitPending` 使用 `let s = defaultStyle.projected(for: tool)` 调 `base.withStyle(s)`（`DrawingSessionSourceGuardTests.swift:214` 精确断言源码含 `base.withStyle(s)`）；而 `DrawingObjectStyleEdit.swift:45` 为 `textColorToken: textColorToken == colorToken ? s.colorToken : textColorToken`。若不处理，即使 `stagedTextCreation` 携带了 `.orange` 字色，`base.textColorToken == base.colorToken` 也会被 `s.colorToken`（默认 `.black`）静默覆盖。
     - **方案**：在 `DrawingSession.commitPending(panelPosition:)` 中，于 `guard mode == .draw` 之后、**`!pendingAnchors.isEmpty` 检查之前**优先处理 `if let staged = stagedTextCreation`：先清 `stagedTextCreation = nil`、校验 `!staged.anchors.isEmpty` 且全锚同周期、构建 `var s = defaultStyle.projected(for: .text); s.colorToken = staged.textColorToken`，以 `staged` 构造 `base`（传 `panelPosition: panelPosition`、`colorToken: staged.textColorToken` 与 `text`/`fontSize`/`textColorToken`/`textForm`/`tailAnchor`），调 `discardPendingAnchors()` 并返回 `base.withStyle(s)`。这样既原样保留 `base.withStyle(s)`（零禁写内联样式字面量，100% 通过 `atomicStyleConstruction` 守卫），又使 `colorToken` 与 `textColorToken` 均原子保留 `staged.textColorToken`，并由 `TrainingEngine.routeDrawingCommit`（`:1472-1473` 已透传全部 text 字段）完整入库。
   - 为保持 `commitPending(`、`routeAndSelect(`、`routeDrawingCommit(`、`setCommittedSelection(`、`setSelection(` 各恰好 1 处调用点的源码守卫：
     - `DrawingSession` 增加内部暂存字段 `private var stagedTextCreation: DrawingObject?`，由 `DrawingEditRouter.commitOrCancelTextEdit` 在 `.creating` 分支（且 trimmed 非空时）装填 `stagedTextCreation` 并调用既有的 `commitPendingAndSelect(panel: edit.panel, mapper: mapper, engine: engine)`；
     - `DrawingSession.commitPending(panelPosition:)` 消费 `stagedTextCreation`，从而 **100% 复用既有提交/可见性门/自动选中/复盘路由链**！
   - `DrawingEditRouter.commitOrCancelTextEdit(engine: TrainingEngine) -> Bool` 行为（唯一文字提交/取消收口函数，`engine.updateDrawingText(` 在全仓仅于此处单点调用）：
     - **G14 门禁**：函数体首先检查 `guard !nodeDragInFlight(engine: engine) else { return false }`（满足 `NodeDragSourceGuardTests` G14 源码字面量门禁）。
     - **Mapper 来源与 §5.1 约束 2 / 空 Mapper fail-closed 声明**：键盘「完成」、工具栏按键、切周期与切后台等提交场景不存在点击事件坐标系，故允许 `commitOrCancelTextEdit` 在函数内部从 `session.viewportMapper(for: edit.panel)` 读取当前视口映射器；所有由图表点击触发的入口仍严格遵循从点击事件提取当前映射器的约束，切周期路径亦在旧周期 `period` 与旧 `mapper` 变更前先执行提交。若取出 `edit` 并调用 `session.clearTextEdit()` 后，`session.viewportMapper(for: edit.panel)` 为 `nil`，则 **fail-closed 直接返回 `false`**（零写盘、无崩溃）。
     - 取出 `let edit = session.activeTextEdit`，立即调 `session.clearTextEdit()`（防重入），校验 `guard let mapper = session.viewportMapper(for: edit.panel) else { return false }`；
     - `let trimmed = edit.draftText.trimmingCharacters(in: .whitespacesAndNewlines)`；
     - **`.creating`**：
       - 若 `trimmed.isEmpty` → 返回 `false`（**Q1 取消创建**：零落库、零撤销记录、清选中）；
       - 若非空 → 构造 `DrawingObject`（显式传 `text: trimmed`、`fontSize: style.fontSize`、`textColorToken: style.textColorToken`、`colorToken: style.textColorToken`、`textForm: style.textForm`、`tailAnchor: tailAnchor`）并经 `stageTextCreation` + `commitPendingAndSelect(panel: edit.panel, mapper: mapper, engine: engine)` 提交：自动落库（训练/replay 写 `drawings` 并自动选中，便于紧接着拖尾巴/调样式）或复盘隔离处理。
     - **`.editing(let drawingID, let originalText)`**：
       - 若 `trimmed.isEmpty || (trimmed == originalText.trimmingCharacters(in: .whitespacesAndNewlines) && edit.draftText == originalText)` → **Q1 恢复原状，零写盘、不删线、不挤掉撤销栈**；
       - 否则先检查 `canEditStyle(engine: engine)`，调 `engine.updateDrawingText(id: drawingID, text: trimmed)`（单条 `.replaced` 撤销记录，保持选中）。
   - 在 `DrawingUndoSourceGuardTests` / `NodeDragSourceGuardTests` 中登记 `updateDrawingText(`（全仓仅在 `commitOrCancelTextEdit` 单点调用）、`applyPanelTextStyleMutation(` 单调点与 `commitOrCancelTextEdit` / `applyTextStyle` 的 `nodeDragInFlight` 门控（详见 D190 §1.3.1）。
4. **手势与生命周期闭环（严格对齐 §8 步骤 1–5）**：
   - **步骤 1（落点创建）**：在 `ChartContainerView.handleDrawingTap` 中，过盾与顶边转发之后：
     1. 若 `session.isTextEditingActive == true` → 无论当前是 `.draw` 还是 `.select`，一律调 `DrawingEditRouter.commitOrCancelTextEdit(engine: engine)` + `rebuildRenderState` 并 `return`（**Q4：一次点屏只定稿关闭输入条，绝不同时落第二个气泡**；新建定稿后自动保留选中，用户可立即拖尾巴/气泡）；
     2. `.draw` 态 + `tool == .text`（且 `!nodeDragInFlight`）：通过 `inputController.tapToAnchor` 取得 `anchor`，取当前 `style = session.textDefaultStyle`，若 `style.textForm != .plain` 计算 `tail = TextTool.defaultTailAnchor(from: anchor, mapper: mapper)` 否则 `nil`，调 `session.beginTextCreation(panel: panel, anchor: anchor, tailAnchor: tail, style: style)` + `rebuildRenderState`；
     3. `.select` 态：`DrawingEditRouter.handleSelectTap` 若未命中节点且命中某条 `.text` 画线 → `setSelection(id: hit.id, panel: panel)`，且仅当 `engine.flow.mode != .review && !hit.locked` 时调 `session.beginTextEditing(drawing: hit, panel: panel, keyboardFocused: false)`（**§8 步骤 5：底栏上方出现保留原文字的输入条，不主动强弹键盘，点输入条才唤起键盘**；若 `hit.locked == true`，仅选中显示气泡与节点，不弹出可编辑输入条）；点中其它非 `.text` 线或点空白清空选中（`clearSelection()` 同步清空 `activeTextEdit`）。
   - **自动提交保护时机**（防止未提交文字意外丢失或被周期切换错算）：
     - **`TrainingEngine.switchPeriodCombo`（关键时序，D31 守卫兼容）**：由于 `switchPeriodCombo` 会立即改写 `upperPanel.period` / `lowerPanel.period` 并调用 `restoreDrawingSessionAfterPeriodChange()`（内部调 `discardPendingAnchors()`），因此必须在 **D31 no-op 早返回守卫（`guard next.upper != upperPanel.period ... else { return }`）之后**、且在 **改写 `period` 与调用 `restoreDrawingSessionAfterPeriodChange()` 之前**，先行执行 `if drawingSession.isTextEditingActive { _ = DrawingEditRouter.commitOrCancelTextEdit(engine: self) }`（此时旧周期 K 线与 `drawingSession.viewportMapper(for:)` 均仍有效；`TrainingView` 的 `.onChange(of: period)` 仅保留幂等兜底；`restoreDrawingSessionAfterPeriodChange()` 保持只用 `discardPendingAnchors()` 不改，守卫 `DrawingGestureSourceGuardTests`）；
     - **其余交互与生命周期入口**：点底栏 ①「类型」键（先 `commitOrCancelTextEdit` 再设 `typeRowExpanded = true`）、切工具或点亮工具转 `.select`（`selectOrToggleTool`）、点顶栏「退出」画线（`toggleDrawing`）、点底栏 🗑 / 🔒 / ↩ / ↪、以及 `scenePhase` 进入 `.inactive` / `.background` 时，先执行 `commitOrCancelTextEdit(engine: engine)`（确保合法已输文字在退出/切后台 flush 前落盘，空文本干净取消）。
5. **键盘防遮挡输入框 UI（`DrawingTextInputBar.swift` & `TrainingView.swift`）**：
   - **文件**：`ios/Contracts/Sources/KlineTrainerContracts/UI/DrawingTextInputBar.swift`（UIKit-gated）。
   - **图表不挤压不变量**：`TrainingView` 内 `chartPanels` 对键盘安全区 `.ignoresSafeArea(.keyboard, edges: .bottom)`，保证系统键盘弹出时主图区高度与 `CoordinateMapper` 零跳动，气泡永远停在用户手指所点的精确 K 线处。
   - **样式面板互斥退让（Q5）**：
     - `TrainingView.stylePanelWillBeVisible` 更新为：
       `showsTradeButtons && isDrawingActive && typeRowExpanded && !engine.drawingSession.isPolylineDraftActive && !engine.drawingSession.isTextEditingActive`
     - `TrainingView` 新增 `.onChange(of: engine.drawingSession.isTextEditingActive) { _, _ in syncPanelShields() }`（紧接 `isPolylineDraftActive` 之后）。
   - **双态贴合布局（对齐 §8 步骤 2–4 & mockup）**：
     - 通过 `NotificationCenter.default` 监听 `UIResponder.keyboardWillChangeFrameNotification` / `keyboardWillHideNotification` 获取精确键盘高度 `keyboardOverlapHeight`；
     - 当键盘打开（`isKeyboardFocused == true`）：输入条（近全宽圆角材质卡片、单行 `TextField("输入标注...", text: ...)` + `@FocusState` 双向绑定 `isKeyboardFocused` + `.submitLabel(.done)` + 清晰清除按钮）贴在系统键盘顶边上方；
     - 按「完成（Done）」收起键盘（`isKeyboardFocused = false`）：输入条平滑下落**紧贴 `DrawingBottomBar` 顶边上方**，保留用户输入文字；再点击输入条卡片任意位置将 `isKeyboardFocused` 设为 `true` 重新唤起系统键盘；
     - 输入条挂载在非布局挤压 overlay 层（仅 `showsTradeButtons && isDrawingActive` 时可显示，**复盘模式 D19 结构不可达**），带 `.contentShape(Rectangle()).onTapGesture { ... }` 吞掉点击事件避免穿透到底层 K 线，并同时将可见输入框区域纳入画线屏蔽（或由 `DrawingTextInputShieldKey` 并入 `refreshShields()`，确保点在输入条上绝不穿透进 `ChartContainerView.handleDrawingTap`）。

---

### D190 · 受影响源码守卫、既有测试迁移与 TDD 测试/门禁矩阵

#### 1.3.1 既有一批 `.text` 测试桩同步迁移（从 P2b 的“未实现工具”改为验证 11/11 全启用 / 迁往 `.ray`）

| 既有测试文件 | P3 同步变更内容 |
|---|---|
| `DrawingToolTypeCaseIterableTests.swift` | `implemented` 断言由 10 工具扩为 11 工具（含 `.text`） |
| `DrawingNodeGeometryTests.swift` | `nodeTableIsSetEquality` 更新为 `toolsWithNodes`（9 个含 `.text`）⊔ `toolsWithoutNodes`（2 个）== `implemented`（11）；原 `.text` 未实现桩改为 `.ray`（验证无注册工具不生节点）并新增 `.text` 三态尾巴节点专项测试 |
| `TrendLineEditRouterTests.swift` | D145 / D183 三集等价 + 节点分区断言更新为 11（`toolsWithNodes(9) ⊔ toolsWithoutNodes(2) == expected11`） |
| `DrawingToolStyleMatrixTests.swift` | `registeredTools` 由 10 扩为 11；`unimplementedTools` 由 3（`.text/.ray/.time`）缩为 2（`.ray/.time`）；补齐 `.text` 全矩阵规则校验 |
| `DrawingObjectStyleEditTests.swift` | `.text` 不再作为“未实现工具”（改用 `.ray` 验证未实现拒改），补测 `.text` `isEditableToolType == true` |
| `DrawingEditDurabilityGateTests.swift` | 原用 `.text` 验证“未实现工具不进命中 / 拒编辑”的桩迁移为 `.ray`（仅保留 D61 与持久层原始数据兼容性验证） |
| `NodeDragPreconditionsTests.swift` | 原 `.text` 未实现工具拒拖桩迁为 `.ray` |
| `DrawingDefaultStyleSanitizeTests.swift` | 原测 `.text` 为未注册表外工具改为验证 `.ray`，并核验 `.text` 按矩阵归一化 |
| `CycleFibTimeRulerIntegrationTests.swift` | L180 ②b 未实现工具拒绝测试将桩由 `.text` 迁为 `.ray` |
| `DrawingUndoSourceGuardTests.swift` | U-G4 表新增 `updateDrawingText: 1`、`updateDrawingTextStyle: 1`、`updateDrawingTextGeometry: 1`（总计 `13 -> 16`）；U-G5 更新为允许 `DrawingEditRouter.swift` 中恰好 2 处紧邻签名后的 `performDrawingAction`（`applyPanelStyleMutation` 与 `applyPanelTextStyleMutation`）；新增 `applyPanelTextStyleMutation(` 与 3 个 `updateDrawingText*` 单调用点/调用归属断言 |
| `DrawingUndoStackTests.swift` | 原用 `.text` 作为“未实现工具”桩的断言（`:221-222` 附近）迁为 `.ray` |
| `DrawingEditRouterTests.swift` | 原用 `.text` 作为“未实现工具”门控的断言（`:345-356` 附近）迁为 `.ray` |
| `UpdateDrawingAnchorTests.swift` | 原用 `.text` 验证未实现工具拒改锚点（`:180` 附近）迁为 `.ray` |
| `DefaultDrawingInputControllerTests.swift` | 更新 `.text` 在 1 锚落点后的 `shouldCommit`（从 `false` 改为 `true`）及 `.ray` 未实现断言（`:138, 167-168` 附近） |
| `TrainingEngineDrawingSessionTests.swift` | 原用 `.text` 作为未实现工具拒绝/选型桩（`:368, 384, 1166` 附近）迁为 `.ray` |
| `ChartContainerViewDrawingSessionTests.swift` | 将原借用 `.text` 验证 `shouldCommit == false` 多锚/未实现行为的测试（`:81-112` 附近）迁为 `.trend` / `.ray` |
| `KLineViewCompileTests.swift` | `:52` `#expect(KLineView.drawingTools[.text] == nil)` 更新为 `KLineView.drawingTools[.text] is TextTool`（未注册工具断言迁往 `.ray`） |
| `RenderStateBuilderTests.swift` | 核对并更新含 `.text` 过滤/渲染的用例为 11/11 全启用 + 覆盖 `.creating`/`.editing` 草稿实时投影 |
| `VisibleDrawingsAnchorIdentityGuardTests.swift` | 按 **D189.2 / Q24** 显式双态例外：仅当 `isTextEditingActive` 时，放行 `.creating`（仅 `isTextEditingActive && drawingModeActive` 追加的 `id == DrawingSession.textDraftPreviewID` 瞬态条目）与 `.editing(let drawingID, _)`（仅目标条目的 `.text` 预览差异）；其余字段/非编辑对象及 `!isTextEditingActive` 态仍钉死与 `engine.drawings` 全等 |
| `NodeDragSourceGuardTests.swift` & `NodeDrag*Tests.swift` | `NodeDragSourceGuardTests` G14 `engineWriteAPILiterals` 补充 `engine.updateDrawingText(`、`engine.updateDrawingTextStyle(`、`session.setTextDefaultStyle(`，期望写入集合加入 `applyPanelTextStyleMutation` / `applyTextStyle` / `commitOrCancelTextEdit` 且全过 `nodeDragInFlight`；G15 `nodeDragOwner` 仅 2 处守卫与 `nodeDragCurrent` 支持 `.textGeometry`；`DrawingNodeDragSessionTests` / `NodeDragRenderOverrideTests` / `NodeDragCandidateTests` / `DrawingNodeDragGeometryTests` / `NodeDragEditRouterGateTests` 补齐 `NodeDragMode.textTail`/`.textTranslate` 与 `NodeDragPayload.textGeometry` 穷尽分支 |
| `DrawingSessionSourceGuardTests.swift` | `drawingSessionMutatorsAreNotPublic` 名单纳入 P3 新增 `internal` mutator（如 `setTextDefaultStyle(`、`stageTextCreation(`、`beginTextCreation(`、`beginTextEditing(`、`updateTextDraft(`、`setTextKeyboardFocused(`、`clearTextEdit(` 等）；`rebuildRenderStateSubscribesToPanelState` 纳入 `activeTextEdit` |
| `DrawingStylePanelSourceGuardTests.swift` | `lifecycleOnChangeHandlersUseFailClosedPendingNotClear` 增加 `.onChange(of: engine.drawingSession.isTextEditingActive)` 切片链校验 |
| `DrawingInteractionUISourceGuardTests.swift` | **两处同步更新**：`:75` `reviewCannotReachSelectMode` 与 `:357-371` `stylePanelDismissesWhenEnteringPolylineDraft`（含 `:360` 精确 RHS 与 `:368` 自检字串），统一更新为含 `&& !engine.drawingSession.isTextEditingActive` |
| `DrawingTapHitShieldTests.swift` | 原 10 工具图标测试更新为 11 工具（含 `.text`），保证 2 行高度 `<= 86pt` 与屏蔽区域完备；新增 `DrawingTextStyleParams` 实例化、禁用态无解释文案与 `DrawingTextInputBar` 基本渲染测试 |

*(注：`DrawingModelP1aTests.swift`、`PersistenceDecoderBoundaryGuardTests.swift`、`Migration0009Tests.swift` 与 `Theme*Tests.swift` 不涉及未实现门控断言，保持原样。)*

#### 1.3.2 P3 新增 TDD 测试矩阵

1. **Host `swift test`（纯几何 / 状态机 / 路由 / 持久化）**：
   - `TextToolTests`：CoreText 测量与自动软换行、`\n` 多行、长文本/极大值 `fontSize`（如 `-10` / `999`）先夹取至 `8...48pt` 与高宽上限防遮屏；三种 `TextForm` 可见性与命中；`.plain` 不渲染尾巴与 `hitTestTail == false`；360° 尾巴（上/下/左/右及拖入气泡内退化保护）；`.borderFilled` 自适应 `.black`/`.white` 昼夜反色文案色；空文本定稿 Object fail-closed 返回 `nil`。
   - `TextNodeAndDragTests`：D11 `marks` 仅投影 `tailAnchor`（绝不投影 `anchors[0]`，`.plain` 或 `tailAnchor == nil` 返回 `[]`，`CandleIndex == Int.min/max` 无溢出崩溃）；`defaultTailAnchor` 边界翻转始终产出 `.real`；尾巴 360° 拖动仅更新 `tailAnchor` 且保持 `.real`；气泡平移同步等量平移 `anchors[0]` 与 `tailAnchor`（含贴边夹取后刚体偏移一致）；D135d 拖动中禁用编辑；`locked == true` 全拦截。
   - `TextStyleRoutingTests`：D11 形式切换 `.borderTransparent -> .plain -> .borderFilled` 完整保留 `tailAnchor` 不丢失，`tailAnchor == nil` 时从 `.plain` 切向带框自动补默认偏移；`.draw` 改样式同步更新 `textDefaultStyle`（仅存内存，不污染持久化 `DrawingDefaultStyle`）+ 选中气泡且单条撤销成对回滚；`.select` 改样式不回写默认；3 个原子引擎 API 全部 6 道门与 D80 空改零副作用验证。
   - `TextInputFlowTests`：落点创建（`isKeyboardFocused = true`）→ 实时输入草稿预览（零 DB 写入）→ Done 收起保持输入条（`isKeyboardFocused = false`）→ 再击重构焦点 → 点屏空白定稿（非空入库并自动选中；纯空白取消不入库不留撤销）→ 选中已定稿气泡弹输入条且不自动弹键盘 → 清空再编辑失焦回退原文字；D19 复盘模式无法选中与弹输入条；`DrawingDefaultStyle` / `CONTRACT_VERSION == "1.17"` / `user_version == 8` 零变更与 `LossyDrawingArray` 持久化往返验证。
2. **Mac Catalyst UIKit / SwiftUI 实测**：
   - `TextToolRenderTests`（UIKit-gated）：验证 `KLineView.draw` 下三种 `TextForm` 实际像素渲染差异、CoreText 文字正立不倒置、`DrawingTextStyleParams` 与 `DrawingTextInputBar` 渲染不崩、`DrawingLayoutInvariantTests` 四态/输入态图表容器尺寸零变化。

#### 1.3.3 全量验证门禁（实施完必跑）

1. `cd ios/Contracts && swift test`（Mac Host 全绿，含 Swift Testing 与 XCTest `Executed N tests, with 0 failures`）
2. Mac Catalyst `xcodebuild build-for-testing` / `test-without-building` + `bash .github/scripts/catalyst-gate.sh` + `bash .github/scripts/catalyst-gate.test.sh`
3. iOS Simulator 编译门：`xcodebuild build -project ios/App/KlineTrainer.xcodeproj -scheme KlineTrainer -destination 'generic/platform=iOS Simulator' CODE_SIGN_ALLOWED=NO`
4. 质量静态检查：`./scripts/quality-check.sh --swift`（无新增复杂度或 SwiftLint 债务）

---

## §2 并行隔离禁区复核（严禁触碰）

- ⛔ `backend/**`、`docs/runbooks/**`、`tools/**`（QMT 重构与轨道 B）
- ⛔ `HomeView.swift`、`HomeContent.swift`、`SettingsPanel.swift`、`SettingsPanelContent.swift`、`HistoryActionSheet.swift`、`HistoryActionContent.swift`、`CacheManager.swift`、`AppRootView.swift`（轨道 D）
- ⛔ `CONTRACT_VERSION`（保持 `"1.17"`）、SQLite schema 迁移与 `DrawingDefaultStyle` 持久化字段

---

## §3 独立评审记录（Review Routing V1.8.1）

| 轮次 | 级别 / 模型 | 只读工具与实证统计 | 结论 | 核心发现与处置摘要 |
|---|---|---|---|---|
| **Round 1** | **L2** · `opencode-go/glm-5.3`（`--thinking high`） | `read: 49, glob: 2, grep: 27`；10375 JSONL events；`errors: []` | `CHANGES_REQUIRED` | 识别 1 Critical（`DrawingObjectStyleEdit.swift:45` 字色覆盖风险）、4 Major（M1 测试桩迁移清单漏项、M2 `VisibleDrawingsAnchorIdentityGuardTests` `.editing` 例外、M3 `DrawingInteractionUISourceGuardTests` `:75` & `:357-371` 两处校验、M4 `switchPeriodCombo` 时序冲突）与 8 Minor → **全部修订落盘** |
| **Round 2** | **L2** · `opencode-go/glm-5.3`（`--thinking high`） | `read: 43, glob: 1, grep: 25`；10150 JSONL events；`errors: []` | `CHANGES_REQUIRED` | 复验 R1 全部 C1/M1/M3/M4/Minor 已修复；新发现 1 Major（Q24 守卫表遗漏 `.creating` 瞬态预览例外）与 7 Minor（G14 `nodeDragInFlight` 字面量、G13 `clearSelection()` 路由、`textDefaultDelta` 撤销回放、空 mapper fail-closed、`isVisible` 委托、`DrawingNodeGeometry.swift:39-40` 注释等）→ **全部修订落盘** |
| **Round 3** | **L2** · `opencode-go/glm-5.3`（`--thinking high`） | `read: 14, glob: 1, grep: 5`；6127 JSONL events；`errors: []` | **`PASS`** | R2 全部 8 项修复复验通过；仅 1 条非阻塞 Minor 行号指针笔误（母 Spec `:201` 实为 `:200`）→ 已在本版同步修正，Spec 达到零阻塞可进入用户确认与 Plan 阶段 |

---

### D191　真机验收修订：静默底栏输入态可直拖 + 选中文字尾巴常显 `◎` 同心圆（2026-12-04，合入 PR #245）

根据真机交互验收与用户确认决议（保留其余工具「先选中再拖节点」既有规则，不扩展未选中直拖）：

1. **解除底栏安静输入条对拖动的封锁**：
   - `DrawingEditRouter.nodeDragPreconditions(engine:panel:point:)` 先复核 `textInputShields`（避免拖穿输入条卡片），随后仅在「系统键盘聚焦弹出中（`isKeyboardFocused == true`）」或「新建草稿尚未落库（`.creating`）」时拒收拖动；当既有已选 `.text` 气泡处于底栏安静编辑态（`.editing` 且 `!isKeyboardFocused`）时，允许用户**直接拖动气泡本体或尾巴尖**，无需先点空白关闭输入条。
   - 键盘按「完成」收起焦点（`isKeyboardFocused` 转为 `false`）时调用 `DrawingEditRouter.commitOrCancelTextEdit(engine: engine, keepEditingBarOpen: true)`：若当前非空草稿尚未入库或文本已修改，先自动提交并选中该气泡，同时保持底栏安静输入条挂载（转入 `.editing(..., keyboardFocused: false)`）以便紧接着拖动气泡或尾巴尖；若仍为空白则维持 `.creating` 输入条等待补充文字。
2. **选中带框文字标注常显 `◎` 同心圆**：
   - `RenderStateBuilder.make` 在计算 `selectedNodeIndex` 时，对任何处于选中态（无论 `.draw` 或 `.select` 模式）的带框 `.text` 标注（`textForm != .plain && tailAnchor != nil`），默认输出 `DrawingNodeGeometry.textTailNodeIndex`（`0`），使尾巴尖节点稳定渲染 `●` + 同墨 `◎` 外环靶标，`.plain` 保持返回 `nil`。
