# P3：文字标注 `TextTool`、3 种形式与可拖尾巴、专属文字样式面板及键盘防遮挡输入交互 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 在独立分支 `feat/drawing-p3-text-tool`（基于 `origin/main` = `3c13ecea`）上交付 iOS 画线工具 P3：实现纯跨平台 `TextTool`（CoreText 排版、3 种 `TextForm`、D11 独立可空 `tailAnchor` 360° 无缝气泡路径与命中）、启用 11/11 全工具、新增内存级 `DrawingTextDefaultStyle` 与 `DrawingSession.TextEditSession` 状态机、补齐 3 个原子引擎写入 API 与 `textDefaultDelta` 成对撤销、实现尾巴 360° 拖动与气泡刚体同步平移、上线文字专属样式面板 `DrawingTextStyleParams` 与键盘防遮挡输入条 `DrawingTextInputBar`，迁移全部 `.text` 测试桩并全绿通过四重验证门禁。

**Architecture:** 跨平台引擎/几何层以 `TextTool.visibleGeometry(drawing:mapper:allowEmptyPlaceholder:)` 为单点真相驱动排版、`hitTestBody`、`hitTestTail`、`isVisible` 与 CoreText 正立渲染；`DrawingNodeGeometry.marks` 为 `.text` 提供 D11 早分流仅投影 `tailAnchor`（禁碰 `anchors[1]`）；`DrawingSession` 新增 `stagedTextCreation` 让 `commitPending(panelPosition:)` 保留 `base.withStyle(s)` 单点语义同时维持 `staged.textColorToken`，并以 `activeTextEdit: TextEditSession?` 驱动零落盘实时草稿渲染；`DrawingEditRouter` 收口 `commitOrCancelTextEdit`、`applyPanelTextStyleMutation`、`panelTextStyle` 与 `applyTextStyle`，在 `TrainingEngine.switchPeriodCombo` 的 D31 no-op 守卫之后、改写 `period` 之前先行提交活跃编辑态；UIKit/SwiftUI 层复用 `DrawingStylePanel`（按 `toolType == .text` 切 `DrawingTextStyleParams`），并将 `DrawingTextInputBar` 挂载于 `.ignoresSafeArea(.keyboard, edges: .bottom)` 的主容器覆盖层上方，彻底隔离复盘模式（D19）与并行禁区。

**Tech Stack:** Swift 6 (`Testing` / `XCTest`)、CoreGraphics、CoreText、SwiftUI / UIKit（`#if canImport(UIKit)` + Mac Catalyst）、GRDB/SQLite（零契约与零 schema 变更）。

**Spec:** [`docs/superpowers/specs/2026-12-04-drawing-tools-P3-text-tool-design.md`](../specs/2026-12-04-drawing-tools-P3-text-tool-design.md)（决策 D184–D190；已通过 L2 Spec Review V1.8.1 `PASS`）

**Plan Review 记录（`review-routing` V1.8.1）：**

```text
Review: Plan Review / docs/superpowers/plans/2026-12-04-drawing-tools-P3-text-tool.md
Tier: L2
Reviewer requested: omp / opencode-go / glm-5.3 / high (repository_read_only, tools: read,grep,glob)
Runtime observed (R1): exit=0, provider=opencode-go, model=glm-5.3, events=13382, tools={read:51,grep:35,glob:7}, errors=[] -> CHANGES_REQUIRED (1 Blocking: Task 6 project/scheme/log args; 3 Major: missing 3 NodeDrag* test files, DrawingObjectStyleEditTests :70/:99-128, handleSelectTap re-tap + G5; 5 Minor: AppColorRGBA, DrawingUndoEntry internal/no-Equatable, DrawingSessionSourceGuardTests blanket check, Task 2 interim note, .github/scripts artifacts list)
Runtime observed (R2): exit=0, provider=opencode-go, model=glm-5.3, events=2612, tools={read:14,grep:11,glob:4}, errors=[] -> PASS
Reason: W3 必需 Plan Review 门；核实 D184–D190 / Q1–Q6 全覆盖、每 Task 编译闭合、16 桩 + 全套源码守卫不变量、以及 CI 门禁命令与并行禁区隔离
Outcome: PASS（0 Critical / 0 Major / 0 Minor）
Rounds: 2 / 3 / 6
Failed invocations: 0
Fallback / escalation: none
Budget extensions: none
Unresolved blockers: none
```

---

## Global Constraints

- **并行隔离禁区（严禁触碰）**：`backend/**`、`docs/runbooks/**`、`tools/**`、`HomeView.swift`、`HomeContent.swift`、`SettingsPanel.swift`、`SettingsPanelContent.swift`、`HistoryActionSheet.swift`、`HistoryActionContent.swift`、`CacheManager.swift`、`AppRootView.swift`。
- **零契约/迁移/持久化默认字段改动**：`Models.CONTRACT_VERSION` 维持 `"1.17"`，`PRAGMA user_version` 维持 `8`，**禁止**改动持久化 `DrawingDefaultStyle`；仅改动 `Models.swift` 中的 `DrawingToolType.implemented`。
- **D11 尾巴存储红线**：`tailAnchor: DrawingAnchor?` 独立存储，**严禁**写入或读取 `anchors[1]`；`TextForm.plain` 切换时保留 `tailAnchor` 数据（§5.10:200），由渲染、`hitTest`、`DrawingNodeGeometry` 统一按 `textForm != .plain` 门控。
- **用户已确认交互与视觉决策（Q1–Q6）**：
  - **Q1**：新建 `.text` 失焦 trim 后为空 → 取消创建（零落库、零撤销、清选中）；重编辑清空失焦或未改 → 恢复原状（零写盘、不删线）。
  - **Q2**：输入条为单行 `TextField` + `.submitLabel(.done)`（「完成」）；气泡按 `min(max(frame.width * 0.65, 60), 220)` 自动软换行，兼容 `\n`，上限 `<= 5` 行且 `<= 45%` 主图高。
  - **Q3**：`.text` 会话默认 `.borderTransparent` / `14pt` / `.orange`；UI 滑块 `10...28pt`；字号先过 `DrawingLabelLayout.sanitizedFontSize`（`8...48pt`）；7 彩 + 1 自适应 `.black`；`.borderFilled` 7 彩配白字，`.black`/`.white` 按昼夜反色（日间黑底白字、夜间白底黑字）。
  - **Q4**：仅 `.text` 已选中 + `!locked` + `!isTextEditingActive` 时接管单指拖移，命中优先级：尾巴尖（`11pt`）> 气泡本体；拖尾巴仅改 `tailAnchor`，拖气泡时 `anchors[0]` 与 `tailAnchor` 刚体同步等量平移；输入条激活期间点击图表任意处先调 `commitOrCancelTextEdit`（不落第二个气泡）。
  - **Q5**：`toolType == .text` 时 `DrawingStylePanel` 参数区切为 `DrawingTextStyleParams`；`isTextEditingActive == true` 时 `stylePanelWillBeVisible` 退让隐藏。
  - **Q6（D19）**：`.review` 仅只读渲染既有 `.text` 标注，不开放落点编辑、选中、输入条及复盘专属控件。
- **关键源码守卫不变量**：
  - `DrawingAutoSelectSourceGuardTests`：`commitPending(` / `routeAndSelect(` / `routeDrawingCommit(` / `setCommittedSelection(` / `setSelection(` 各保持恰好 1 处调用点；
  - `DrawingSessionSourceGuardTests`：零新增 `public func`；`atomicStyleConstruction` 保持 `base.withStyle(s)` 且禁止内联 `*: s.*` 字面量；`rebuildRenderState` 在 `guard bounds.width > 0` 前读取 `activeTextEdit`；
  - `NodeDragSourceGuardTests`：G2（零 `DrawingHitTester`）、G10（`applyNodeDragOverride` 零写入）、G13（`DrawingSession` 恰 2 处 `endNodeDrag()`）、G14（全部引擎/会话写入函数全含 `nodeDragInFlight(`）、G15（`nodeDragOwner =` 恰 2 处）；
  - `DrawingUndoSourceGuardTests`：U-G4（精确写入计数 `13 -> 16`）、U-G5（仅 `applyPanelStyleMutation` 与 `applyPanelTextStyleMutation` 调 `performDrawingAction`）；
  - `DrawingStylePanelSourceGuardTests` & `DrawingInteractionUISourceGuardTests`：`DrawingStylePanel.swift` 零 `.padding(`、单 `.contentShape(Rectangle())` 先于 `.onTapGesture {}`、2 处 `DrawingTypeOverlay(...)` 签名与 `DrawingStyleParams(style: style, enabled: styleEnabled, toolType: toolType,` 保留、`stylePanelWillBeVisible`（`:75` 与 `:357-371` 两处）及 `.onChange` 链全走 `syncPanelShields()`；
  - `VisibleDrawingsAnchorIdentityGuardTests`：仅按 Q24 双态例外放行 `isTextEditingActive` 下的 `.creating` 瞬态条目与 `.editing` `.text` 实时预览。

## Review Focus

1. **损坏持久化 `fontSize`（`-10` / `0` / `999`）、空定稿文本与极限 `candleIndex`（`Int.min`/`Int.max`）防崩溃/防溢出**：`TextTool.visibleGeometry`、`DrawingNodeGeometry.marks` 与 `DrawingNodeDrag` 在 `CTFramesetter` 和索引加减前均先行 clamp / `subtractingReportingOverflow`，既不卡死主线程也不发生整数陷阱（Task 1 `TextToolTests` + Task 4 `TextNodeAndDragTests`）。
2. **`DrawingObjectStyleEdit.swift:45` 覆盖 `.text` 字色风险 + `G13` 2 调用点不变量**：验证 `commitPending` 的 `stagedTextCreation` 分支构造 `effectiveStyle` 并原样过 `base.withStyle(s)` 后 `.orange`/用户所选字色 100% 留存且 `atomicStyleConstruction` 仍绿；`beginTextCreation` 走 `clearSelection()` 清拖不破坏 `G13`（Task 3 `TextEngineAndSessionTests`）。
3. **`switchPeriodCombo` 先提交再切周期与 nil mapper fail-closed**：验证在 `activeTextEdit` 非空期间触发切周期（包括 no-op 重复档位与真实切档位两种情况），`commitOrCancelTextEdit` 于旧 `period`/旧 `mapper` 失效前落盘或取消、且 `restoreDrawingSessionAfterPeriodChange()` 与 D31 顺序守卫不变（Task 4 `TextInputFlowTests`）。
4. **气泡刚体平移边界夹取、`tailAnchor` 拖入气泡退化与 `VisibleDrawingsAnchorIdentityGuardTests` 双态例外**：验证 `.textTranslate` 贴主图边夹取时用 `netIdx`/`netPrice` 刚体同步移尾巴、`tailPoint` 落入 `bubbleRect.insetBy(dx: -4, dy: -4)` 时不画自交畸形尖刺但仍保留 `.real` 尾巴节点，以及 `.creating`/`.editing` 与退出编辑后的 `visibleDrawings` 全等收敛（Task 4 `TextNodeAndDragTests` & `TextInputFlowTests`）。
5. **键盘防遮挡容器零缩放、`DrawingTextInputBar` 屏蔽不误点提交及 D19 复盘隔离**：验证主图 `chartPanels` 在输入条切换与样式面板显隐中 frame 零变化、点击输入条卡片不穿透触发 `handleDrawingTap`、`.review` 模式下 `.draw`/`.select`/UI 均无法拉起文字编辑或破坏 `stylePanelWillBeVisible`（Task 5 `DrawingInteractionUISourceGuardTests` / `DrawingTapHitShieldTests` + Task 6 `TextToolRenderTests`）。

---

### Task 1：`TextTool` 纯跨平台排版（CoreText）、360° 无缝气泡路径与三种形式渲染

**Files:**
- Create: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/TextTool.swift`
- Create: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/TextToolTests.swift`

**Interfaces:**
- Consumes: `DrawingTool`, `DrawingAnchor`, `DrawingObject`, `DrawingColorToken`, `TextForm`, `CoordinateMapper`, `AppColorScheme`, `DrawingColorResolver.resolve(_:scheme:)`, `DrawingLabelLayout.sanitizedFontSize(_:)`, `DrawingNodeGeometry.hitRadius`.
- Produces:
  - `public struct TextBubbleGeometry: Equatable, Sendable { public let bubbleRect: CGRect; public let textRect: CGRect; public let tailPoint: CGPoint?; public let tailBaseA: CGPoint?; public let tailBaseB: CGPoint?; public let displayText: String; public let isPlaceholder: Bool; public let clampedFontSize: CGFloat }`
  - `@MainActor public struct TextTool: DrawingTool`（`type == .text`, `requiredAnchors == 1...1`, `triggersLoupeOnDrag == false`）
  - `nonisolated public static func visibleGeometry(drawing: DrawingObject, mapper: CoordinateMapper, allowEmptyPlaceholder: Bool = false) -> TextBubbleGeometry?`
  - `nonisolated public static func defaultTailAnchor(from anchor: DrawingAnchor, mapper: CoordinateMapper) -> DrawingAnchor`
  - `nonisolated public static func filledForegroundRGBA(token: DrawingColorToken, scheme: AppColorScheme) -> AppColorRGBA`
  - `nonisolated public static func hitTestBody(drawing: DrawingObject, point: CGPoint, mapper: CoordinateMapper, allowEmptyPlaceholder: Bool = false) -> Bool`
  - `nonisolated public static func hitTestTail(drawing: DrawingObject, point: CGPoint, mapper: CoordinateMapper, allowEmptyPlaceholder: Bool = false) -> Bool`
  - `public func render(ctx: CGContext, mapper: CoordinateMapper, drawing: DrawingObject, scheme: AppColorScheme, isSelected: Bool, allowEmptyPlaceholder: Bool)` 与协议方法 `render(...)` / `hitTest(...)` / `isVisible(...)`

- [ ] **Step 1: 编写失败单测 `TextToolTests.swift`**
  - 测基础契约：`type == .text`、`requiredAnchors == 1...1`、`triggersLoupeOnDrag == false`。
  - 测坏数据与空文本：`drawing.text` 为 `""` / `"   \n "` 且 `allowEmptyPlaceholder == false` 时，`visibleGeometry == nil`、`isVisible == false`、`hitTest == false`；传入 `allowEmptyPlaceholder == true` 或 `id == "__text_draft_preview__"` 时返 `isPlaceholder == true` 且 `displayText == "输入标注..."`；持久化损坏 `fontSize`（`-50` / `0` / `999`）被 `sanitizedFontSize` 夹取为 `8...48pt`，超长换行文本宽 `<= 220pt` 且 `textRect.height <= min(frame.height * 0.45, ceil(clamped * 1.4) * 5)`；`anchors[0].candleIndex == Int.min` / `Int.max` 不溢出不崩溃（`.visibleGeometry == nil`）。
  - 测 3 种 `TextForm` 与 `tailAnchor`：`defaultTailAnchor` 默认向右下（`+28, +34`）并在右/下边界贴边时自动向左/上翻转，产出同周期且可投影为有效屏幕点；`.plain` 时即便 `tailAnchor != nil` 仍有 `tailPoint == nil` 且 `hitTestTail == false`；`.borderTransparent` / `.borderFilled` 在上/下/左/右 360° 方位 `tailPoint != nil`、`tailBaseA/tailBaseB != nil` 且 `hitTestTail` 仅命中外伸三角区（<= `10pt`）；尾巴拖入 `bubbleRect.insetBy(dx: -4, dy: -4)` 时退化 `tailBaseA == nil, tailBaseB == nil` 但 `tailPoint` 保留；离屏但连接线贯穿 `frame` 时仍可见。
  - 测昼夜反色与 host CGContext 渲染：`filledForegroundRGBA` 对 7 彩色恒白 `(1,1,1,1)`，对 `.black`/`.white` 在 `.light` 下白字、`.dark` 下黑字；用 CoreGraphics bitmap context 绘制三种 `TextForm` 与 `isSelected: true/false` 验证像素非空、`.borderFilled` 有填充像素且选中不染蓝。

- [ ] **Step 2: 运行定向 `swift test` 验证红灯**
  - Run: `TMPDIR=/tmp CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache swift test --disable-sandbox --package-path ios/Contracts --filter "TextToolTests"`
  - Expected: FAIL（`TextTool` 尚未定义）。

- [ ] **Step 3: 实现 `TextTool.swift`**
  - 仅 `import Foundation`、`import CoreGraphics`、`import CoreText`（严禁 `#if canImport(UIKit)`）。
  - 实现 `TextBubbleGeometry`、`visibleGeometry(drawing:mapper:allowEmptyPlaceholder:)`（`maxBubbleWidth = min(max(frame.width * 0.65, 60), 220)`、带框 `hPad = 10, vPad = 6, r = 7`、纯字 `hPad = 4, vPad = 2, r = 4`、`CTFramesetter` 换行测量 + 5 行/45% 高度裁剪、主图尺寸门、overflow 与 finite 校验）、360° 射线求交无缝闭合 `CGMutablePath`（`bubbleRect.insetBy(dx: -4, dy: -4)` 退化保护）、`defaultTailAnchor`（使用 `mapper.xToIndex(targetX)` 直接取 `Int`）、`filledForegroundRGBA`、`hitTestBody`、`hitTestTail`、`hitTest`、`isVisible`（委托 `visibleGeometry(..., allowEmptyPlaceholder: false) != nil`）与 `render`（先裁主图、同色柔光/虚线选中反馈、`ctx.scaleBy(x: 1, y: -1)` 正立绘制 `CTFrameDraw`）。

- [ ] **Step 4: 运行定向 `swift test` 验证转绿**
  - Run: `TMPDIR=/tmp CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache swift test --disable-sandbox --package-path ios/Contracts --filter "TextToolTests"`
  - Expected: PASS（0 failures）。

- [ ] **Step 5: 提交 Task 1**
  - ```bash
    git add ios/Contracts/Sources/KlineTrainerContracts/Drawing/TextTool.swift \
      ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/TextToolTests.swift
    git commit -m "feat(drawing): add cross-platform TextTool with CoreText layout and 360-degree tail"
    ```

---

### Task 2：11/11 工具解禁、`DrawingStyleAvailability`、`DrawingNodeGeometry` D11 尾巴节点与 16 处既有 `.text` 桩迁移

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Models/Models.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingToolRegistry.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingStyleAvailability.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingNodeGeometry.swift`
- Modify: 16 个既有 `.text` 桩测试文件：
  - `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingToolTypeCaseIterableTests.swift`
  - `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingNodeGeometryTests.swift`
  - `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/TrendLineEditRouterTests.swift`
  - `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingToolStyleMatrixTests.swift`
  - `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingObjectStyleEditTests.swift`
  - `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingEditDurabilityGateTests.swift`
  - `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/NodeDragPreconditionsTests.swift`
  - `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingDefaultStyleSanitizeTests.swift`
  - `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/CycleFibTimeRulerIntegrationTests.swift`
  - `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingUndoStackTests.swift`
  - `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingEditRouterTests.swift`
  - `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/UpdateDrawingAnchorTests.swift`
  - `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DefaultDrawingInputControllerTests.swift`
  - `ios/Contracts/Tests/KlineTrainerContractsTests/TrainingEngineDrawingSessionTests.swift`
  - `ios/Contracts/Tests/KlineTrainerContractsTests/Render/ChartContainerViewDrawingSessionTests.swift`
  - `ios/Contracts/Tests/KlineTrainerContractsTests/Render/KLineViewCompileTests.swift`

**Interfaces:**
- Consumes: `TextTool`（Task 1）。
- Produces:
  - `DrawingToolType.implemented`（11 工具含 `.text`）；`DrawingToolRegistry.tools[.text] = TextTool()`
  - `DrawingStyleAvailability.styleRules[.text]`
  - `DrawingNodeGeometry.textTailNodeIndex = 0`、`DrawingNodeGeometry.toolsWithNodes`（9 个含 `.text`）、`marks(for:mapper:isVisible:maxAnchors:)` D11 `.text` 早分流（仅投影 `tailAnchor`）。

- [ ] **Step 1: 更新既有测试与守卫（16 文件先改写期望为 11/11 与 `.ray` 桩 + `DrawingNodeGeometryTests` 三态尾巴节点专项）**
  - 按 Spec D190 §1.3.1 清单同步 16 个文件（其中 `DrawingObjectStyleEditTests.swift` 须同步更新：`:70` 循环 `for t: DrawingToolType in [.text, .ray, .time]` 改为 `[.ray, .time]`、`:99–128` 原「未注册工具（.text）：原样保留 .left/.show」更新为 `.text` 经 `styleRules` 归一化至 `.hidden` 并将未注册兜底验证迁为 `.ray`；`ChartContainerViewDrawingSessionTests` 借用 `.text` 测 `shouldCommit == false` 迁为 `.trend` 或 `.ray`；`DefaultDrawingInputControllerTests` `.text` 1 锚 `shouldCommit == true`；`KLineViewCompileTests` `KLineView.drawingTools[.text] is TextTool`；其余未实现桩迁为 `.ray`；`DrawingNodeGeometryTests` 新增 `.text` 三态 `marks` 测试：`.plain` 空、`.borderTransparent`/`.borderFilled` 且 `tailAnchor == nil` 空、有 `tailAnchor` 仅产出 `.real(index: textTailNodeIndex, ...)` 且 `Int.min` 溢出转 `.proxy`）。

- [ ] **Step 2: 运行受影响测试集验证红灯**
  - Run: `TMPDIR=/tmp CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache swift test --disable-sandbox --package-path ios/Contracts --filter "DrawingNodeGeometryTests|DrawingToolStyleMatrixTests|DrawingToolTypeCaseIterableTests|DefaultDrawingInputControllerTests"`
  - Expected: FAIL（`.text` 尚未解禁与注册）。

- [ ] **Step 3: 启用 `.text` 注册、规则与 `DrawingNodeGeometry` D11 节点投影**
  - `Models.swift`：`DrawingToolType.implemented` 追加 `.text`（11 工具，`CONTRACT_VERSION` 不动）。
  - `DrawingToolRegistry.swift`：注册 `.text: TextTool()`。
  - `DrawingStyleAvailability.swift`：`styleRules` 新增 `.text`（`renderableLineSubType: { _ in true }`、`uiLineSubTypeEnabled: { _ in false }`、`labelModeEnabled: { _, _ in false }`、`defaultLineSubType: .straight`；保持 6 处 `styleRules[` 查表不变）。
  - `DrawingNodeGeometry.swift`：新增 `public static let textTailNodeIndex = 0`；`toolsWithNodes` 加入 `.text`（9 个）；更新 `:37-40` 注释显式登记 `.text` D11 早分流例外；`marks` 在 `drawing.toolType == .text` 时早分流仅安全投影 `drawing.tailAnchor`（绝不碰 `anchors[0]`/`anchors[1]`，`.plain` 或 `tailAnchor == nil` 返 `[]`）。

- [ ] **Step 4: 全量 host `swift test` 验证全绿**
  - Run: `TMPDIR=/tmp CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache swift test --disable-sandbox --package-path ios/Contracts`
  - Expected: PASS（0 failures；注：`KLineViewCompileTests` 属 `#if canImport(UIKit)`，将于 Task 6 Catalyst 实测一并编译验证；另 Task 2 到 Task 5 过渡窗口间 `.text` 新建交互尚未上线，既有 `.text` 尾巴节点拖动改道将于 Task 4–5 闭合，Task 2 仅担保编译与全量 host 单测全绿）。

- [ ] **Step 5: 提交 Task 2**
  - ```bash
    git add ios/Contracts/Sources/KlineTrainerContracts/Models/Models.swift \
      ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingToolRegistry.swift \
      ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingStyleAvailability.swift \
      ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingNodeGeometry.swift \
      ios/Contracts/Tests/
    git commit -m "feat(drawing): enable TextTool across registry, availability, node geometry, and test stubs"
    ```

---

### Task 3：内存级 `DrawingTextDefaultStyle`、文字编辑状态机、`DrawingUndoEntry.textDefaultDelta` 与 3 个原子引擎写入 API

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Models/DrawingEnums.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingUndoEntry.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingSession.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingEngine.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingSessionSourceGuardTests.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingUndoSourceGuardTests.swift`
- Create: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/TextEngineAndSessionTests.swift`

**Interfaces:**
- Consumes: `DrawingObject`, `DrawingAnchor`, `DrawingColorToken`, `TextForm`, `PanelId`.
- Produces:
  - `public struct DrawingTextDefaultStyle: Equatable, Sendable`（`fontSize = 14`, `textColorToken = .orange`, `textForm = .borderTransparent`, `uiFontSizeRange = 10...28`）与 `public struct DrawingTextDefaultStyleDelta: Equatable, Sendable { public let before: DrawingTextDefaultStyle; public let after: DrawingTextDefaultStyle }`
  - `DrawingUndoEntry`（`internal` 结构体，无 `Equatable`）新增尾参默认值 `var textDefaultDelta: DrawingTextDefaultStyleDelta? = nil`
  - `DrawingSession.TextEditSession`（`Kind.creating(anchor:tailAnchor:style:)`, `.editing(drawingID:originalText:)`, `panel`, `draftText`, `isKeyboardFocused`）、`DrawingSession.textDraftPreviewID`、`textDefaultStyle`、`activeTextEdit`、`isTextEditingActive`、`stagedTextCreation`，及全部 `internal` mutators（`setTextDefaultStyle`, `stageTextCreation`, `beginTextCreation`, `beginTextEditing`, `updateTextDraft`, `setTextKeyboardFocused`, `clearTextEdit`）
  - `TrainingEngine.updateDrawingText(id:text:) -> Bool`、`updateDrawingTextStyle(id:fontSize:textColorToken:textForm:tailAnchor:) -> Bool`、`updateDrawingTextGeometry(id:anchor:tailAnchor:) -> Bool`

- [ ] **Step 1: 编写失败测试 `TextEngineAndSessionTests.swift` + 同步守卫期望**
  - 在 `DrawingSessionSourceGuardTests.swift` 确保全部新增 mutator 为 `internal`（守卫 `drawingSessionMutatorsAreNotPublic` 禁止 `\n    public func `）并按需增补存在性检查；在 `DrawingUndoSourceGuardTests.swift` 将 U-G4 写入表加上 `updateDrawingText: 1`、`updateDrawingTextStyle: 1`、`updateDrawingTextGeometry: 1`（`13 -> 16`）。
  - 在 `TextEngineAndSessionTests.swift` 编写测试：
    - `DrawingTextDefaultStyle` 默认值（`14`, `.orange`, `.borderTransparent`, `10...28`），持久化 `DrawingDefaultStyle` 未增删字段；
    - `DrawingSession` 状态机：`beginTextCreation` 自动清空已有选中及节点拖动且不打破 G13、`beginTextEditing` 拒收 `locked == true` 或非 `.text`、`updateTextDraft`、`setTextKeyboardFocused`、`deactivate()`/`setMode(.draw)`/`discardPendingAnchors()` 均清空 `activeTextEdit`；
    - **C1 修复关键测项**：`stageTextCreation` 携带 `.orange` + `.borderTransparent` + `fontSize: 16` + `tailAnchor` 后调用 `commitPending(panelPosition: 0)`（即便此时 `defaultStyle.colorToken == .black` 且 `pendingAnchors.isEmpty`），产出对象的 `colorToken == .orange`、`textColorToken == .orange`、`textForm == .borderTransparent`、`fontSize == 16`、`tailAnchor != nil`；
    - 3 个引擎原子 API：逐条覆盖 6 道门（`.review` 拒写、`locked` 拒写、非 `.text` 拒写、lossy 拒写、跨周期 `tailAnchor`/`anchor` 拒写、非法越界 `fontSize` 拒写但放行带回既有越界值改颜色/形式、空/纯空白 `updateDrawingText` 拒写）、D80 未变短路零 `drawingsRevision` 递增与零入栈、`textDefaultDelta` 随 `performDrawingAction` 与 `applyUndoEntry` 成对撤销/重做及独立修改默认时让栈顶同区失效。

- [ ] **Step 2: 运行定向 `swift test` 验证红灯**
  - Run: `TMPDIR=/tmp CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache swift test --disable-sandbox --package-path ios/Contracts --filter "TextEngineAndSessionTests|DrawingSessionSourceGuardTests|DrawingUndoSourceGuardTests"`
  - Expected: FAIL（新增类型与引擎写入 API 尚未定义）。

- [ ] **Step 3: 实现模型、状态机、Undo 与原子写入 API（严守不增 `NodeDragMode` 新 case 以保每步可编译）**
  - `DrawingEnums.swift`：新增 `DrawingTextDefaultStyle` 与 `DrawingTextDefaultStyleDelta`（不碰 `DrawingDefaultStyle`）。
  - `DrawingUndoEntry.swift`：末尾追加 `var textDefaultDelta: DrawingTextDefaultStyleDelta?` 并更新 `init(..., textDefaultDelta: DrawingTextDefaultStyleDelta? = nil)`（遵守文件内尾参默认约定，无 `Equatable`）。
  - `DrawingSession.swift`：加入 `TextEditSession`、`textDraftPreviewID = "__text_draft_preview__"`、`textDefaultStyle`、`activeTextEdit`、`isTextEditingActive`、`stagedTextCreation`、`internal` mutators（`beginTextCreation` 通过 `clearSelection()` 清拖，严守 G13；`setMode(_:)`、`deactivate()`、`discardPendingAnchors()` 联动清 `activeTextEdit`/`stagedTextCreation`）；在 `commitPending(panelPosition:)` 中于 `guard mode == .draw` 后、`!pendingAnchors.isEmpty` 前优先消费 `stagedTextCreation`，构造 `var s = defaultStyle.projected(for: .text); s.colorToken = staged.textColorToken`，以 `staged` 建 `base`（`colorToken: staged.textColorToken`, `textColorToken: staged.textColorToken`, `panelPosition: panelPosition`），调 `discardPendingAnchors()` 后返 `base.withStyle(s)`（原样通过 `atomicStyleConstruction`）。
  - `TrainingEngine.swift`：`DrawingActionScope` 加 `textDefaultBefore`；`performDrawingAction` 同步追踪 `textDefaultChanged`、使 `scope.delta == nil` 时失效 `drawingUndoEntry?.textDefaultDelta = nil` 并写入 `DrawingUndoEntry.textDefaultDelta`；`applyUndoEntry` 回放 `entry.textDefaultDelta`；实现 `updateDrawingText`、`updateDrawingTextStyle`、`updateDrawingTextGeometry`（6 道门 + D80 + `recordDrawingUndoDelta(.replaced(...))` + `drawingsRevision += 1`）。

- [ ] **Step 4: 全量 host `swift test` 验证转绿**
  - Run: `TMPDIR=/tmp CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache swift test --disable-sandbox --package-path ios/Contracts`
  - Expected: PASS（0 failures）。

- [ ] **Step 5: 提交 Task 3**
  - ```bash
    git add ios/Contracts/Sources/KlineTrainerContracts/Models/DrawingEnums.swift \
      ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingUndoEntry.swift \
      ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingSession.swift \
      ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingEngine.swift \
      ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingSessionSourceGuardTests.swift \
      ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingUndoSourceGuardTests.swift \
      ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/TextEngineAndSessionTests.swift
    git commit -m "feat(drawing): add text session state machine, undo delta, and atomic engine writers"
    ```

---

### Task 4：尾巴/气泡刚体拖动、`DrawingEditRouter` 文字样式与提交路由、`RenderStateBuilder` 草稿投影与 `switchPeriodCombo` 时序

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingSession.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingNodeDrag.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/ChartContainerView.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingEditRouter.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingEngine.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/KLineRenderState.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/RenderStateBuilder.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingUndoSourceGuardTests.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/ChartEngine/NodeDragSourceGuardTests.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/VisibleDrawingsAnchorIdentityGuardTests.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingNodeDragSessionTests.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingNodeDragGeometryTests.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/NodeDragEditRouterGateTests.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Render/NodeDragCandidateTests.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Render/NodeDragRenderOverrideTests.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Render/RenderStateBuilderTests.swift`
- Create: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/TextNodeAndDragTests.swift`
- Create: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/TextStyleRoutingTests.swift`
- Create: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/TextInputFlowTests.swift`

**Interfaces:**
- Consumes: `TextTool`, `DrawingNodeGeometry`, `DrawingSession.TextEditSession`, `TrainingEngine.updateDrawingText*`.
- Produces:
  - `DrawingSession.NodeDragMode`（`.textTail`, `.textTranslate`）与 `NodeDragPayload.textGeometry(anchor: DrawingAnchor, tailAnchor: DrawingAnchor?)`
  - `DrawingEditRouter.panelTextStyle(engine:) -> DrawingTextDefaultStyle`、`applyPanelTextStyleMutation(_:engine:)`、`applyTextStyle(_:engine:)`、`commitOrCancelTextEdit(engine:) -> Bool`
  - `KLineRenderState.editingTextDrawingID: DrawingID?`（init 默认 `nil`）与 `RenderStateBuilder.visibleDrawings` 实时 `.creating`/`.editing`/`.textGeometry` 投影

- [ ] **Step 1: 编写失败测试 `TextNodeAndDragTests` / `TextStyleRoutingTests` / `TextInputFlowTests` 并更新对应守卫**
  - `DrawingUndoSourceGuardTests.swift`：U-G5 更新为允许 `DrawingEditRouter.swift` 中恰好 2 处紧邻签名后的 `performDrawingAction`（`applyPanelStyleMutation` 与 `applyPanelTextStyleMutation`），并增补 `updateDrawingText(` / `updateDrawingTextStyle(` / `updateDrawingTextGeometry(` / `applyPanelTextStyleMutation(` 单调用点/调用归属断言。
  - `NodeDragSourceGuardTests.swift`：G14 `engineWriteAPILiterals` 补充 `engine.updateDrawingText(`、`engine.updateDrawingTextStyle(`、`session.setTextDefaultStyle(`，期望写入集合纳入 `applyPanelTextStyleMutation` / `applyTextStyle` / `commitOrCancelTextEdit` 并校验全含 `nodeDragInFlight(`；G15 `nodeDragCurrent` 覆盖 `.textGeometry`。
  - `VisibleDrawingsAnchorIdentityGuardTests.swift`：按 Spec Q24 显式双态例外放行 `isTextEditingActive` 下的 `.creating` 瞬态条目（`id == DrawingSession.textDraftPreviewID`, `drawingModeActive == true`）与 `.editing` 目标条目的 `.text` 实时预览。
  - 更新 `DrawingNodeDragSessionTests`、`DrawingNodeDragGeometryTests`、`NodeDragEditRouterGateTests`、`NodeDragCandidateTests`、`NodeDragRenderOverrideTests`、`RenderStateBuilderTests` 对 `.textTail`/`.textTranslate`/`.textGeometry` 与文字预览覆写的覆盖。
  - 新增 `TextNodeAndDragTests`（`.textTail` 360° 拖动与贴边保 `.real`、拖入气泡内部仍合法；`.textTranslate` 贴边夹取后 `anchors[0]` 与 `tailAnchor` 用相同 `netIdx`/`netPrice` 刚体同步平移、`locked` 与 `isTextEditingActive` 时 `nodeDragPreconditions == false`）、`TextStyleRoutingTests`（`.borderTransparent -> .plain -> .borderFilled` 保留 `tailAnchor`、`nil` 切有框补默认、`.draw` 联动默认 + 气泡单撤销、`.select` 不回写默认）、`TextInputFlowTests`（创建/空白取消/非空入库并自动选中/重编辑清空回退/未改零写入/首次点选 vs 已选中再次单击 `.text` 均触发 `beginTextEditing(..., keyboardFocused: false)` 且 `!review && !locked`/非 `.text` 线清编辑态/工具切换与 `selectOrToggleTool` 提交/`switchPeriodCombo` D31 重复档 no-op 不误清 vs 真切周期在旧 `period` 有效时先提交再 `restoreDrawingSessionAfterPeriodChange()`/空 mapper fail-closed/D19 `.review` 不进编辑）。

- [ ] **Step 2: 运行定向 `swift test` 验证红灯**
  - Run: `TMPDIR=/tmp CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache swift test --disable-sandbox --package-path ios/Contracts --filter "TextNodeAndDragTests|TextStyleRoutingTests|TextInputFlowTests|VisibleDrawingsAnchorIdentityGuardTests|NodeDragSourceGuardTests|DrawingAutoSelectSourceGuardTests"`
  - Expected: FAIL（拖动载荷、路由方法与渲染投影尚未实现）。

- [ ] **Step 3: 实现拖动载荷、路由器、切周期提前提交与 `RenderStateBuilder` 投影**
  - `DrawingSession.swift`：`NodeDragMode` 加 `.textTail`/`.textTranslate`；`NodeDragPayload` 加 `.textGeometry(anchor: DrawingAnchor, tailAnchor: DrawingAnchor?)`（`nodeDragCurrent` 返 `anchor`）。
  - `DrawingNodeDrag.swift`：实现 `.textTail`（在 `oldTail` 叠加位移后按 `DrawingNodeGeometry.marks` 为 `.real` 幂等夹取）与 `.textTranslate`（将 `oldAnchor` 夹取在可见主图框且 `TextTool().isVisible == true`，取 `netIdx`/`netPrice` 刚体同步平移 `oldTail`）。
  - `ChartContainerView.swift`（`#if canImport(UIKit)` 内）：同步扩展 `finalizeAndCommit` 的 `switch payload` 处理 `case .textGeometry(let anchor, let tail): _ = engine.updateDrawingTextGeometry(id: owner.drawingID, anchor: anchor, tailAnchor: tail)`，保证 Catalyst 全分支穷尽编译不断档。
  - `DrawingEditRouter.swift`：
    - 更新 `nodeDragPreconditions`：`guard !session.isTextEditingActive else { return false }`；
    - 实现 `panelTextStyle(engine:)`、`applyPanelTextStyleMutation(_:engine:)`（函数体紧接签名包入 `engine.performDrawingAction { guard !nodeDragInFlight(engine: engine) else { return } ... }`）、`applyTextStyle(_:engine:)`（首段 `guard !nodeDragInFlight(engine: engine) else { return }`，遵循 §5.10:200 & D11 保留/补充 `tailAnchor`）；
    - 实现 `commitOrCancelTextEdit(engine:) -> Bool`（首段 `guard !nodeDragInFlight(engine: engine) else { return false }`；取出 `edit` 即清 `session.clearTextEdit()`；`guard let mapper = session.viewportMapper(for: edit.panel) else { return false }`；严格执行 Q1 创建/重编辑逻辑）；
    - 在 `selectOrToggleTool`（以及路由切换工具路径）中先调用 `_ = commitOrCancelTextEdit(engine: engine)`；
    - 在 `handleSelectTap`（`DrawingEditRouter.swift:661-670`）严守 G5 仅保留原有 **1 处** `session.setSelection(id: hit.id, panel: panel)` 调用点，并在两个命中子分支同时按需激活编辑态：
      - 若命中当前已选中项（`session.selectedDrawingID == hit.id && session.selectedPanel == panel`）：先执行既有 `session.clearSelectedNode()`，若 `hit.toolType == .text && engine.flow.mode != .review && !hit.locked` 则调 `session.beginTextEditing(drawing: hit, panel: panel, keyboardFocused: false)`（实现 Q1 / §8 步骤 5「再次单击已定稿气泡重新编辑」）；
      - `else` 分支先执行既有唯一 `session.setSelection(id: hit.id, panel: panel)`（切线或首次选中；其中 `setSelection`/`clearSelection` 同步清理旧 `activeTextEdit`），若 `hit.toolType == .text && engine.flow.mode != .review && !hit.locked` 则紧接调 `session.beginTextEditing(drawing: hit, panel: panel, keyboardFocused: false)`。
  - `TrainingEngine.swift`：`switchPeriodCombo` 在 `guard next.upper != upperPanel.period || next.lower != lowerPanel.period else { return }`（D31 no-op 守卫）**之后**、且在改写 `upperPanel.period`/`lowerPanel.period` 与 `restoreDrawingSessionAfterPeriodChange()` **之前**，调用 `if drawingSession.isTextEditingActive { _ = DrawingEditRouter.commitOrCancelTextEdit(engine: self) }`。
  - `KLineRenderState.swift` & `RenderStateBuilder.swift`：`KLineRenderState` 增加 `public let editingTextDrawingID: DrawingID?`（默认 `nil`）；`RenderStateBuilder.applyNodeDragOverride` 处理 `.textGeometry`（G10 零写入）；`visibleDrawings` 追加 `.creating`（`textDraftPreviewID`）与 `.editing`（原位 `text = edit.draftText`）投影；`make` 注入 `editingTextDrawingID`（仅当 `activeTextEdit` 匹配 `panel` 与当前周期的 `.editing` id）。

- [ ] **Step 4: 全量 host `swift test` 验证转绿**
  - Run: `TMPDIR=/tmp CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache swift test --disable-sandbox --package-path ios/Contracts`
  - Expected: PASS（0 failures）。

- [ ] **Step 5: 提交 Task 4**
  - ```bash
    git add ios/Contracts/Sources/KlineTrainerContracts/ \
      ios/Contracts/Tests/KlineTrainerContractsTests/
    git commit -m "feat(drawing): wire text node drag, style/commit routing, render projections, and period-switch commit"
    ```

---

### Task 5：UIKit 渲染、点击/拖动交互接线、专属文字样式面板与键盘防遮挡输入条

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/KLineView.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/KLineView+Drawing.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/ChartContainerView.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingSession.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/DrawingTypeOverlay.swift`
- Create: `ios/Contracts/Sources/KlineTrainerContracts/UI/DrawingTextStyleParams.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/DrawingStylePanel.swift`
- Create: `ios/Contracts/Sources/KlineTrainerContracts/UI/DrawingTextInputBar.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingView.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingSessionSourceGuardTests.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Render/DrawingStylePanelSourceGuardTests.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Render/DrawingInteractionUISourceGuardTests.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Render/DrawingTapHitShieldTests.swift`

**Interfaces:**
- Consumes: `TextTool`, `DrawingTextDefaultStyle`, `DrawingSession.activeTextEdit`, `DrawingEditRouter.panelTextStyle` / `applyPanelTextStyleMutation` / `commitOrCancelTextEdit`, `KLineRenderState.editingTextDrawingID`.
- Produces:
  - `DrawingTextStyleParams: View`（字号 `10...28pt` `Slider` step `1`、7 彩 + 1 自适应色块、①②③ 形式卡片，零 `@State`，无禁用解释字）
  - `DrawingTextInputBar: View`（单行 `TextField("输入标注...", ...)` + `@FocusState` 双向绑定 `isKeyboardFocused` + `.submitLabel(.done)` + 键盘 frame 监听贴键盘顶/贴底栏上方切换 + `DrawingTextInputShieldKey` 区域上报）
  - `DrawingStylePanel`（带默认值参数 `textStyle` / `onTextStyleChange`、`paramsContent` 保留 `DrawingStyleParams(style: style, enabled: styleEnabled, toolType: toolType,`、零 `.padding(`、单 `.contentShape(Rectangle())`）
  - `DrawingTypeOverlay`（11 工具 6+5、`#ic-annotate` 纯气泡轮廓 + `"标注"`）

- [ ] **Step 1: 同步更新源码守卫与 `DrawingTapHitShieldTests`**
  - `DrawingSessionSourceGuardTests.swift`：`rebuildRenderStateSubscribesToPanelState` 纳入 `activeTextEdit`。
  - `DrawingStylePanelSourceGuardTests.swift`：`lifecycleOnChangeHandlersUseFailClosedPendingNotClear` 增加 `.onChange(of: engine.drawingSession.isTextEditingActive)` 切片校验（紧接 `isPolylineDraftActive` 后、`engine.tick.globalTickIndex` 前）。
  - `DrawingInteractionUISourceGuardTests.swift`：**两处同步更新**：`:75` `reviewCannotReachSelectMode` 与 `:357-371` `stylePanelVisibilityPredicateIsExactlyTheThreeWayConjunction` / `g4bRejectsBroadenedPredicate`（含 `:360` 精确 RHS 与 `:368` 自检样本），统一更新为 `showsTradeButtons && isDrawingActive && typeRowExpanded && !engine.drawingSession.isPolylineDraftActive && !engine.drawingSession.isTextEditingActive`。
  - `DrawingTapHitShieldTests.swift`：更新 10 工具图标测试至 11 工具（含 `.text`、2 行高 `<= 86pt`），补 `DrawingTextStyleParams` 与 `DrawingTextInputBar` 实例化与禁用无解释文案断言（`#if canImport(UIKit)`）。

- [ ] **Step 2: 运行 host 源码守卫确认红灯（待源码改完即绿）**
  - Run: `TMPDIR=/tmp CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache swift test --disable-sandbox --package-path ios/Contracts --filter "DrawingSessionSourceGuardTests|DrawingStylePanelSourceGuardTests|DrawingInteractionUISourceGuardTests"`
  - Expected: FAIL（源码待接线）。

- [ ] **Step 3: 接线 UIKit 渲染、点击/拖动拾取、文字样式面板与防遮挡输入条**
  - `KLineView.swift` & `KLineView+Drawing.swift`：透传 `renderState.editingTextDrawingID`；渲染 `.text` 时若 `drawing.id == DrawingSession.textDraftPreviewID || drawing.id == editingTextDrawingID` 且为 `TextTool`，调 `textTool.render(..., allowEmptyPlaceholder: true)` 展示 `"输入标注..."` 占位轮廓；否则走标准 `tool.render(...)`。
  - `DrawingSession.swift` & `ChartContainerView.swift`：
    - `DrawingSession` 增加轻量化 `private(set) var textInputShieldRect: CGRect?`（在 `"chart"`/`trainingContent` 对应面板局部坐标系中由 `DrawingTextInputBar` 的 `.preference(key:)` 上报、退出 `isTextEditingActive` 时清 `nil`，供 `handleDrawingTap` 在过既有 `shield` 时一并屏蔽输入条区域点击，不干扰 `DrawingStylePanelSourceGuardTests` 的 `syncPanelShields`）；
    - `ChartContainerView.rebuildRenderState` 在 `guard bounds.width > 0` **之前**显式读取 `_ = engine.drawingSession.activeTextEdit`；
    - `ChartContainerView.handleDrawingTap` 在过盾与顶边转发后：若 `session.isTextEditingActive` 则直接 `_ = DrawingEditRouter.commitOrCancelTextEdit(engine: engine); rebuildRenderState(bounds: view.bounds); return`；`.draw` 下若 `tool == .text`（且 `engine.flow.mode != .review`、`!DrawingEditRouter.nodeDragInFlight(engine: engine)`），先 `tapToAnchor`，若 `textDefaultStyle.textForm != .plain` 计算 `TextTool.defaultTailAnchor`，调 `session.beginTextCreation(...)` + `rebuildRenderState` + `return`（不走 `addAnchor`/`commitPendingAndSelect`）；
    - `ChartContainerView.captureNodeDragCandidate` 当选中工具为 `.text` 时：先查 `DrawingNodeGeometry.hitTestNode` → `.textTail`（`anchorIndex: DrawingNodeGeometry.textTailNodeIndex`），否则查 `TextTool.hitTestBody` → `.textTranslate`（`anchorIndex: 0`），均未命中返 `nil` 放行 D10/D32（绝不引入 `DrawingHitTester`）。
  - `DrawingTypeOverlay.swift`：`row2Tools` 增 `.text`（5 个 + `Spacer()` + `⇅`），新增 `#ic-annotate` 纯对话气泡轮廓（无内嵌 `T`）与 `.accessibilityLabel("标注")`。
  - `DrawingTextStyleParams.swift`：实现 `DrawingTextStyleParams`（字号滑块 `10...28pt` + 7+1 色块含历史 `.white` 等价 `.black` 高亮 + ①②③ 预览卡片 `"边框透明字"`/`"填充反色字"`/`"无框纯色字"`）。
  - `DrawingStylePanel.swift`：加带默认值参数 `textStyle` / `onTextStyleChange`，抽出 `paramsContent` 在 `toolType == .text` 时切 `DrawingTextStyleParams`，`else` 分支原样保留 `DrawingStyleParams(style: style, enabled: styleEnabled, toolType: toolType,`（零 `.padding(`、单 `.contentShape(Rectangle())`）。
  - `DrawingTextInputBar.swift`：监听 `UIResponder.keyboardWillChangeFrameNotification` / `keyboardWillHideNotification` 计算 `keyboardOverlapHeight`；单行 `TextField("输入标注...", text: ...)` + `@FocusState` 与 `isKeyboardFocused` 双向同步 + `.submitLabel(.done)`（收起键盘设 `isKeyboardFocused = false` 但保留输入条紧贴 `DrawingBottomBar` 顶边上方）+ 清除钮 + 点击卡片重唤键盘 + `.contentShape(Rectangle()).onTapGesture {}` 吞点 + 上报全局/图区坐标给 `textInputShieldRect`。
  - `TrainingView.swift`：`stylePanelWillBeVisible` 末尾加入 `&& !engine.drawingSession.isTextEditingActive`；增加 `.onChange(of: engine.drawingSession.isTextEditingActive) { _, _ in syncPanelShields() }`（位于 `isPolylineDraftActive` 与 `tick.globalTickIndex` 之间）；`ChartPanelsContainer` 带默认值接收 `textStyle` / `onTextStyleChange` 并透传 `DrawingStylePanel`；`trainingContent` 容器加 `.ignoresSafeArea(.keyboard, edges: .bottom)` 确保 `chartPanels` 与底栏在键盘弹起时零位移、零缩放；挂载 `DrawingTextInputBar` overlay（仅 `showsTradeButtons && isDrawingActive && engine.drawingSession.isTextEditingActive`）；将 `_ = DrawingEditRouter.commitOrCancelTextEdit(engine: engine)` 接入 ①「类型」按钮、`toggleDrawing`、🗑 / 🔒 / ↩ / ↪、以及 `scenePhase` `.inactive` / `.background`。

- [ ] **Step 4: 全量 host `swift test` 验证转绿**
  - Run: `TMPDIR=/tmp CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache swift test --disable-sandbox --package-path ios/Contracts`
  - Expected: PASS（0 failures；包括全部 16 项守卫测试全绿）。

- [ ] **Step 5: 提交 Task 5**
  - ```bash
    git add ios/Contracts/Sources/KlineTrainerContracts/ \
      ios/Contracts/Tests/KlineTrainerContractsTests/
    git commit -m "feat(ui): wire TextTool rendering, DrawingTextStyleParams, and anti-occlusion DrawingTextInputBar"
    ```

---

### Task 6：Mac Catalyst 实测（`TextToolRenderTests`）、基线同步与全量四重验证门禁

**Files:**
- Create: `ios/Contracts/Tests/KlineTrainerContractsTests/Render/TextToolRenderTests.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Render/DrawingLayoutInvariantTests.swift`
- Modify: `.github/scripts/catalyst-uikit-baseline.txt`、`.github/scripts/catalyst-total-baseline.txt`、`.github/scripts/fixtures/pass-main-current.log`、`.github/scripts/fixtures/all-passed.tests.json`（由真跑日志/result bundle 与 `.github/scripts/uikit-expected-tests.py` 重新生成；`catalyst-gate.test.sh` 作为闸门自测脚本直接运行，无需例行手改）

**Interfaces:**
- Consumes: Task 1–5 全部跨平台与 UIKit/SwiftUI 产成品。
- Produces: Catalyst UIKit 像素/排版/不变量实测证据、最新 Catalyst 基线与四重全绿验证结果。

- [ ] **Step 1: 编写 UIKit-gated `TextToolRenderTests.swift` 与扩展 `DrawingLayoutInvariantTests.swift`**
  - `TextToolRenderTests.swift`（`#if canImport(UIKit)`）：
    - 在真实 `KLineView` 上验证 `.borderTransparent`、`.borderFilled`（含日间/夜间 `.black` 反色）、`.plain` 三种形式实际绘制出非空且彼此可区分的像素，`UIGraphics` / CoreText 文字正立方向正确；
    - 验证 `KLineView` 对活跃 `.creating` / `.editing` 空文本预览渲染 `"输入标注..."` 占位轮廓；
    - 验证 `ChartContainerView.handleDrawingTap` 在 `isTextEditingActive` 时一次点击定稿且不落第二个气泡，`.draw` 落 `.text` 进入创建态；
    - 验证 `DrawingTextStyleParams`、`DrawingTextInputBar` 与 `DrawingStylePanel(toolType: .text)` 在 Mac Catalyst `ImageRenderer` 下正常渲染不崩溃。
  - `DrawingLayoutInvariantTests.swift`：补充对比 `toolType: .text` 面板打开及 `isTextEditingActive == true`（样式面板自动隐藏）下 `ChartPanelsContainer` 本体 frame 与三态完全逐像素一致。

- [ ] **Step 2: 运行 Mac Catalyst 编译与全量测试，并同步 Catalyst 基线**
  - 按 `.github/workflows/catalyst-build.yml` 真跑包内全套测试并输出 `.xcresult` 与日志：
    ```bash
    rm -rf /tmp/catalyst.xcresult /tmp/catalyst-build.log
    (cd ios/Contracts && set -o pipefail && xcodebuild test \
      -scheme KlineTrainerContracts-Package \
      -destination 'platform=macOS,variant=Mac Catalyst' \
      -only-testing:KlineTrainerContractsTests \
      -derivedDataPath /tmp/derived \
      -resultBundlePath /tmp/catalyst.xcresult 2>&1 | tee /tmp/catalyst-build.log)
    ```
  - 基于 `/tmp/catalyst-build.log` 与 `/tmp/catalyst.xcresult`（配合 `.github/scripts/uikit-expected-tests.py` 等既有基线工具）更新 `.github/scripts/catalyst-uikit-baseline.txt`、`.github/scripts/catalyst-total-baseline.txt` 及 `.github/scripts/fixtures/`（`pass-main-current.log`、`all-passed.tests.json`），然后先后执行闸门自测与实跑闸门：
    - `bash .github/scripts/catalyst-gate.test.sh`
    - `bash .github/scripts/catalyst-gate.sh /tmp/catalyst-build.log`
  - Expected: 全部 PASS（0 skipped / 0 missing / 0 failures）。

- [ ] **Step 3: 跑齐四重最终验证门禁（全部必须绿灯）**
  1. Host `swift test`：`TMPDIR=/tmp CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache swift test --disable-sandbox --package-path ios/Contracts`
  2. Mac Catalyst 门（按 `.github/workflows/catalyst-build.yml` 完整复跑）：
     ```bash
     rm -rf /tmp/catalyst.xcresult /tmp/catalyst-build.log
     (cd ios/Contracts && set -o pipefail && xcodebuild test \
       -scheme KlineTrainerContracts-Package \
       -destination 'platform=macOS,variant=Mac Catalyst' \
       -only-testing:KlineTrainerContractsTests \
       -derivedDataPath /tmp/derived \
       -resultBundlePath /tmp/catalyst.xcresult 2>&1 | tee /tmp/catalyst-build.log)
     bash .github/scripts/catalyst-gate.test.sh
     bash .github/scripts/catalyst-gate.sh /tmp/catalyst-build.log
     ```
  3. iOS Simulator 编译门（按 `.github/workflows/app-build.yml`）：
     ```bash
     xcodebuild build \
       -project ios/KlineTrainer/KlineTrainer.xcodeproj \
       -scheme KlineTrainer \
       -destination 'generic/platform=iOS Simulator' \
       -derivedDataPath /tmp/app-derived \
       CODE_SIGNING_ALLOWED=NO 2>&1 | tee /tmp/app-build.log
     ```
  4. 代码质量静态检查：`./scripts/quality-check.sh --swift`（核查无新增高复杂度或 SwiftLint 债务；若命中新增方法复杂度告警须先拆小再通过）

- [ ] **Step 4: 提交 Task 6**
  - ```bash
    git add ios/Contracts/Tests/KlineTrainerContractsTests/Render/TextToolRenderTests.swift \
      ios/Contracts/Tests/KlineTrainerContractsTests/Render/DrawingLayoutInvariantTests.swift \
      .github/scripts/catalyst-uikit-baseline.txt \
      .github/scripts/catalyst-total-baseline.txt \
      .github/scripts/fixtures/
    git commit -m "test(drawing): add TextTool Catalyst render tests and sync Catalyst baselines"
    ```

---

## Plan Self-Review 核查

1. **Spec coverage**：D184（Task 2）、D185（Task 1）、D186（Task 2/3/4/5）、D187（Task 3）、D188（Task 4/5）、D189（Task 3/4/5）、D190 §1.3.1–§1.3.3（Task 2–6 全覆盖）；未漏任何需求。
2. **Step scan**：每项 Step 均为单一明确动作（写失败测 → 验证失败 → 精确签名实现 → 跑通验证 → 提交），无空泛 `"TBD"` 或伪代码替代真实实现。
3. **Type consistency**：`TextBubbleGeometry`、`visibleGeometry(drawing:mapper:allowEmptyPlaceholder:)`、`DrawingTextDefaultStyle`、`DrawingTextDefaultStyleDelta`、`TextEditSession`、`textDraftPreviewID`、`NodeDragMode.textTail`/`.textTranslate`、`NodeDragPayload.textGeometry`、`editingTextDrawingID`、`DrawingTextStyleParams`、`DrawingTextInputBar` 跨 Task 命名与签名完全一致。
4. **Review Focus**：全部 5 条高风险失效模式均已在对应 Task 的测试步骤中显式覆盖。
5. **Proportion**：各 Task 编译粒度合理，无跨 Task 未完成枚举编译断层（Task 3 不提前加 `NodeDragMode` case，Task 4 连同 `ChartContainerView.finalizeAndCommit` 一次闭合）。
