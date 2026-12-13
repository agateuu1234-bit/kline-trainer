# 画线交互三项体验升级 Design Specification

- **Topic / Task ID**: `drawing-ux-dodge-swipe-guard-bar-handedness`
- **Date**: 2026-12-13
- **Branch**: `feat/drawing-ux-dodge-swipe-guard-bar-handedness`（自最新 `origin/main` `d593b20d9fc0baeb3b688f3b9f8b4af377cc0b64` 切出，含 PR #281 D2a 与 PR #282）
- **Workflow Tier**: W3 — Full（跨手势仲裁、120Hz 渲染避让时序、未完成草稿拦截与多端底栏布局；遵循 `workflow-routing`、`review-routing`、`engineering-quality`、`Superpowers`）
- **Minimum OS Target**: `IPHONEOS_DEPLOYMENT_TARGET = 17.6`（`ios/Contracts/Package.swift` `.iOS(.v17)`），兼容 **iPad mini 7 (iPadOS 18+)** 与 **2017 iPad Pro (最高 iPadOS 17.7)**；严禁无守卫调用 iOS 18+ API。

---

## 1. 需求范围与用户拍板决策（Provenance）

用户于 2026-12-13 针对三项需求与 4 项产品取舍（**Q1–Q4**）明确答复「都按照建议来」，作为本 Spec 权威基线：

1. **需求一：全端统一画线样式面板自动避让手指（对标放大镜）**
   - 覆盖全部设备/方向/单双屏场景：iPad / iPhone、横屏 / 竖屏、双屏 / 单屏（全屏）。
   - 横屏（水平双屏或单屏）：左右侧自动避让（含 24pt 滞回）。
   - 竖屏双屏（上下分屏）：iPad 与 iPhone 均自动停靠到未操作面板的对侧（上区触碰停靠 `.bottom`，下区触碰停靠 `.top`）。
   - 竖屏单屏（全屏）：对标 `DrawingLoupeGeometry+SinglePane.swift`，基于 `touchYInPanel` 相对 `panelHeight`（含 24pt 滞回区间）在 `.top` / `.bottom` 间自动避让。
   - **Q4-1（全端放大镜压制一致性）**：`DrawingStylePanelLayout.shouldSuppressForLoupe` 统一为 `drawingModeActive && isLoupeActive`（含 iPhone 竖屏单/双屏）；单屏竖屏自动避让到 `.top` 时，在 `DrawingShieldFrameKey` 测量与 `.onGeometryChange` **之后**追加 `singlePanePeriodBarHeight` 顶部间距，不遮挡 `SinglePanePeriodBar` 且不引入隐形死区盾。
   - 与手动 `⇅` / `⇄` 切换无状态冲突；严格遵守 touch-down 只读及 120Hz 拖拽过程零 SwiftUI 避让刷新不变量（仅在点击/拖拽落定提交后通知避让）；每次自动切位后 `.coordinateSpace(name: "chart")` + `.onGeometryChange` + `refreshShields()` 实时收敛，旧半区零残盾。

2. **需求二：画线模式下防误触竖滑切周期（保留切周期能力 + 保护未完成草稿）**
   - 不采用完全禁用切周期方案，确保画线态下仍可直接切周期看图。
   - **Q1 = 方案 1B（常规画线态防误触）**：进入画线模式后，通过独立 `VerticalPeriodSwipePolicy.guarded`（经 `ChartGestureArbiter.verticalPeriodSwipePolicyProvider` 注入）关闭划中触发（`allowMidStrokeTrigger = false`）、禁用 16pt 短轻拂（`allowShortFlick = false`）、关闭实时竖滑拖拽（`allowInteractiveVerticalDrag = false`），仅在抬手结算：同时满足 **净竖移 `|dy| >= 72pt`** 且 **竖直主导比 `|dy| > |dx| * 1.8`** 才触发切周期；单指水平平移全程零阻断且不触犯 `DrawingGestureSourceGuardTests`。
   - **Q2 = 方案 2A + Q3 = 全部未落定草稿态（防丢线保护）**：
     - 保护范围：`isPolylineDraftActive || !pendingAnchors.isEmpty`（覆盖折线草稿及趋势线/通道/黄金分割等已落首锚未成图的半成品）。
     - 拦截口径：画线态竖滑、单屏顶部 `SinglePanePeriodBar` 选周期、外接键盘切周期快捷键（`↑`/`↓`）若检测存在未完成草稿且目标切周期真实有效（非边界 no-op），均暂停直接切换，弹出确认框 **「当前有未完成的划线草稿」**，提供：
       - **「完成并切换」**（仅当 `canFinishUnfinishedDraftForPeriodSwitch` 为 `true`——当前即折线草稿 `>= 2` 锚时显示；先提交成图成功后再执行原切周期意图）；
       - **「放弃草稿并切换」**（destructive：直接执行原切周期意图并由 `restoreDrawingSessionAfterPeriodChange()` 丢弃 pending 锚）；
       - **「取消」**（cancel：关闭弹框，保留草稿现状）。

3. **需求三：iPad 横屏/宽屏画线底栏紧凑归组 + 左/右手对齐切换键**
   - **Q4-2**：在 `isCompactLandscape || isSpaciousWidth` 下，将 `DrawingBottomBar` 核心操作键（`类型`、`🔒`、`🗑`、`↩`、`↪`、复盘 `👁`、`⚙`）紧凑归组并移除组内 `Spacer()`；新增与 `PolylineDraftBottomBar` / `TradeActionBar` / `ReviewControlBar` 一致的 `LandscapeHandednessToggleButton`（共用 `@AppStorage("klineTrainer.landscapeHandedness")`），支持左对齐 / 右对齐整组一键切换。
   - 左手对齐且处于 `isCompactLandscape || isSpaciousBottomBar` 时，`DrawingSettingsPopover` 锚点跟随切换至 `.bottomLeading`（贴近紧凑组左侧的 `⚙` 键）。
   - 保持 `BottomBarMetrics.height(isCompactLandscape:)` 四底栏等高零跳动不变量，以及 iPhone 390pt / Split View 窄屏（`!isCompactLandscape && !isSpaciousWidth`）原有分布不压缩、不溢出、零回归。

---

## 2. 硬约束与不可破坏不变量

### 2.1 仓库与交付红线
- `backend/`、`CONTRACT_VERSION.json`、`ios/Contracts/Package.resolved` **零改动**。
- 严守盲测防剧透、仅在本分支 `feat/drawing-ux-dodge-swipe-guard-bar-handedness` 开发。
- `ios/Contracts/Sources/` **零编译警告**（`.github/scripts/catalyst-gate.sh` 强制检查）。
- `IPHONEOS_DEPLOYMENT_TARGET = 17.6` 不变；无未守卫 iOS 18+ API。

### 2.2 D2a 与 PR #282 已验证能力零回归
- `.coordinateSpace(name: "chart")` 覆盖叠加层，自动避让或手动 `⇅`/`⇄` 切位后通过 `.onGeometryChange(for: CGRect.self)`、`.id(stylePanelShieldIdentity)`、`.task(id: stylePanelPosition)`、`.task(id: landscapeStylePanelSide)` 与 `syncPanelShields()` 即时收敛屏蔽盾，绝不残留隐形死区盾。
- `DrawingLoupeIntegrationTests` 120Hz 时序与性能不变量：`onSingleTouchDown`、`touchesBegan`、`UIPanGestureRecognizer.began/.changed` 节点拖拽帧**严禁**触发 `onDrawingTouchPoint`，仅点击落定与拖拽 `.ended` 提交后通知。
- PR #282 `11pt` 折线草稿节点点击半径与 `shouldRecoverMicroSlipAsTap`（18pt 微滑恢复）不受画线防误触参数影响；双/单屏放大镜、iPad 边缘节点拖点、Apple Pencil 5 项手势与 iPhone 现有正常体验零回归。

### 2.3 源码结构守卫契约（保留 vs 明确演进）
- **严格保留不破**：
  - `DrawingGestureSourceGuardTests`：`GestureClassifiers.swift` 严禁出现 `drawingTakesOver`、`DrawingModePanPolicy`、`panPolicyInDrawingMode`；`ChartGestureArbiter.handleSinglePan`..`handleTwoFingerPan` 切片体内严禁出现 `drawingMode`、`panPolicyInDrawingMode`；`TrainingEngine.restoreDrawingSessionAfterPeriodChange()` 保留 `discardPendingAnchors()` 且不得调用 `deactivate()` / `cancel()`；`TrainingEngine.switchPeriodCombo(direction:)` 保持 no-op 判据在 `.periodComboSwitched` 之前且保留 D31 切片结构。
  - `TrainingViewShellSourceGuardTests`：`ChartContainerView.swift` 严禁出现 `allowsVerticalPeriodSwipe`；4 个底栏保持 `.frame(height: BottomBarMetrics.height(isCompactLandscape: ...))`；`DrawingBottomBar` 与 `PolylineDraftBottomBar` 均挂于 `showsDrawingShell && isDrawingActive` 内；`toggleDrawing()` 与 `drawingModeActive.onChange` 交易安全清零契约不变。
  - `DrawingStylePanelSourceGuardTests`：`DrawingStylePanel.swift` 零 `.padding(`；`ChartPanelsContainer` 中 `DrawingShieldFrameKey.self` 仍在 `.padding(.horizontal, 8)` 与 `.padding(.vertical, 8)` **之前**，`beforeMeasure` 片段内零 `.padding(`。
  - `DrawingBottomBarHeightTests`：iPhone 390pt/430pt/734pt 与 iPad 窄/宽屏四底栏等高（误差 `<= 0.5pt`）。
- **明确随设计同步演进的测试/守卫**：
  - `TrainingLayoutMetricsTests`：更新旧有仅限 `.padOrDesktop` 竖屏双屏避让与仅限横向/iPad 放大镜压制的断言（原 `#405-411`、`#486-493`、`#528-535`），补充全端竖屏单/双屏自动避让、滞回死区与全端 `shouldSuppressForLoupe` 用例。
  - `DrawingInteractionUISourceGuardTests.bottomBarHasExactlyFiveKeys`：`DrawingBottomBar` 引入 `LandscapeHandednessToggleButton(`（其内含 `Button` 声明）后，精确核对新结构按钮计数与 `LandscapeHandednessToggleButton(` 接线，保持所有权限谓词、可访问性、复盘 Key 6 原生 `Menu` 与文案守卫不降级。
  - `.github/scripts/catalyst-gate.sh` & 夹具：若 Catalyst 新增测试导致基线预期数量变化，按仓库流程同步基线与自测夹具并确保 `catalyst-gate.sh`（`GATE PASS`）与 `catalyst-gate.test.sh` 全绿。

---

## 3. 方案对比与选型（Approaches）

### 3.1 需求一：`onDrawingTouchPoint` 传递面板高度与单屏竖屏避让
- **备选 A（新增第 4 参数）**：改为 `(PanelId, CGPoint, CGFloat, CGFloat)`。缺点：破坏所有既有 `{ _, _, _ in }` 闭包签名（含 `DrawingLoupeIntegrationTests`），迁移噪音大。
- **选定方案 B（第 3 参由 `CGFloat` 升级为 `CGSize`）**：`onDrawingTouchPoint: ((PanelId, CGPoint, CGSize) -> Void)?` 一次传递 `view.bounds.size`（宽 + 高），保留 3 元闭包参数位，兼顾简洁性与类型安全。
- **竖屏避让统一模型**：将原先拆裂的 `resolvedVerticalDualDockPosition` 升级为全端通用的竖屏避让函数族（见 §4.1）：双屏按对侧面板避让（iPad & iPhone），单屏按 `touchYInPanel` 相对 `panelHeight * 0.5 ± hysteresis(24pt)` 在 `.top` / `.bottom` 间避让（iPad & iPhone）。

### 3.2 需求二第 1 层：常规画线态防误触竖滑
| 方案 | 门槛与触发时机 | 优缺点对比 | 结论 |
|---|---|---|---|
| 1A 中等门槛 | `56pt` / `1.5x` / 抬手结算 | 对轻微斜拉仍较敏感，24cm 平板大幅拖点微滑易破 56pt | 不选 |
| **1B 高门槛抬手结算** | **关闭划中触发、禁 16pt 短轻拂、禁实时竖拖；抬手 `|dy| >= 72pt` 且 `|dy| > |dx| * 1.8`** | **彻底隔离落点微滑与斜向平移误触；保留单指竖滑直切能力与单指水平平移完全独立** | **选定** |
| 1C 强制双指竖滑 | 画线时禁用单指竖滑，仅允许双指竖滑 | 单手手持 iPhone / Pencil 单笔操作无法切周期 | 不选 |

### 3.3 需求二第 2 层：未完成草稿态防丢线保护
| 方案 | 触发交互 | 优缺点对比 | 结论 |
|---|---|---|---|
| **2A 确认对话框** | **「完成并切换（成图条件满足时）」/「放弃草稿并切换」/「取消」** | **兼顾安全与效率：既不丢已绘多锚点折线，又允许用户在切周期前一键收尾成图或主动放弃** | **选定** |
| 2B 禁止并轻提示 | 阻塞切周期并 Toast「请先完成或取消当前划线」 | 安全但用户想快速放弃半成品并看图时需多步先点取消 | 不选 |
| 2C 双指强制切换 | 单指拦截、双指跳过 | 学习成本高，与本仓 RFC-C「单指竖滑切周期」心智不统一 | 不选 |

### 3.4 需求三：`DrawingBottomBar` 紧凑归组与左/右手对齐
- **备选**：保留 `.frame(maxWidth: 720)` 居中并内部紧凑。缺点：在 iPad 1024–1366pt 横屏下整条被限宽在中间，无法真正靠左/靠右贴手，与 `TradeActionBar` / `PolylineDraftBottomBar` 行为割裂。
- **选定方案**：当 `usesHandednessCluster = isCompactLandscape || isSpaciousWidth` 时采用与 `PolylineDraftBottomBar` 一致的全宽 `HStack` + `Spacer(minLength: 12)` 镜像布局（对齐 `TradeActionBar` / `ReviewControlBar` 的左右手切换交互，且 `DrawingBottomBar` 不限宽 720pt）：`LandscapeHandednessToggleButton` 与紧凑归组的核心键分居两侧；`usesHandednessCluster == false`（iPhone 竖屏及 `< 560pt` 窄分屏）保持原样式零改动。

---

## 4. 模块契约与详细设计

### 4.1 需求一：全端统一画线样式面板自动避让
1. **`ChartContainerView.swift`**：
   - `onDrawingTouchPoint` 类型改为 `((PanelId, CGPoint, CGSize) -> Void)?`（同步更新 `ChartContainerView` 存储属性、`init` 与 `Coordinator` 属性/方法）。
   - `notifyDrawingTouchIfUnshielded(_ point: CGPoint)` 在已有 `view.bounds.width > 0`、`view.bounds.height > 0` 与双盾判定后调用 `onDrawingTouchPoint?(panel, point, view.bounds.size)`。
   - **时序不变**：仅在 `handleDrawingTap` 提交分支 `defer` 与 `handleNodeDrag` `.ended` 分支调用，绝不接入 `touchesBegan` / `onSingleTouchDown` / 拖拽 `.began` `.changed`。

2. **`TrainingLayoutMetrics.swift` (`DrawingStylePanelLayout`)**：
   - 新增纯函数 `autoDodgedVerticalPosition(touchYInPanel: CGFloat?, panelHeight: CGFloat, currentPosition: DrawingStylePanelPosition, hysteresis: CGFloat = 24) -> DrawingStylePanelPosition`：
     - `touchYInPanel` / `panelHeight` 非有限数或 `panelHeight <= 0` → 返回 `currentPosition`。
     - `safeHysteresis = (hysteresis.isFinite && hysteresis >= 0) ? hysteresis : 0`、`midY = panelHeight * 0.5`。
     - `currentPosition == .bottom` 时：`y > midY + safeHysteresis ? .top : .bottom`。
     - `currentPosition == .top` 时：`y < midY - safeHysteresis ? .bottom : .top`。
   - 新增全端统一函数 `resolvedVerticalDockPosition(drawingModeActive: Bool, panel: PanelId, touchYInPanel: CGFloat, panelHeight: CGFloat, paneMode: PaneDisplayMode, dualPaneAxis: DualPaneLayoutAxis, currentPosition: DrawingStylePanelPosition, hysteresis: CGFloat = 24) -> DrawingStylePanelPosition`：
     - `guard drawingModeActive, dualPaneAxis == .vertical else { return currentPosition }`
     - `.dual` → `panel == .upper ? .bottom : .top`（iPad 与 iPhone 竖屏双屏一致）。
     - `.single` → `autoDodgedVerticalPosition(touchYInPanel: touchYInPanel, panelHeight: panelHeight, currentPosition: currentPosition, hysteresis: hysteresis)`（iPad 与 iPhone 竖屏单屏一致）。
   - 同步更新 `resolvedVerticalDualDockPosition(deviceFamily:drawingModeActive:panel:paneMode:dualPaneAxis:currentPosition:)`：放开对 `deviceFamily == .padOrDesktop` 的限制，使双屏竖屏在 iPhone 与 iPad 均返回对侧面板 `.bottom` / `.top`（保持原签名兼容现有调用与测试）。
   - 统一 `shouldSuppressForLoupe(...) -> Bool`：`return drawingModeActive && isLoupeActive`（全端一致：横竖屏、单双屏、iPad/iPhone 放大镜激活期间均暂避样式面板）。

3. **`TrainingView.swift` 与 `ChartPanelsContainer`**：
   - `handleLandscapeDrawingTouch(panel:at:panelSize:)`（或保留私有调用口径更新为 `panelSize: CGSize`）：
     - `landscapeStylePanelSide = DrawingStylePanelLayout.resolvedLandscapeDockSide(..., panelWidth: panelSize.width, ...)`；
     - `stylePanelPosition = DrawingStylePanelLayout.resolvedVerticalDockPosition(..., touchYInPanel: point.y, panelHeight: panelSize.height, ...)`。
   - **单屏顶部避让 `SinglePanePeriodBar` 防遮挡**：在 `ChartPanelsContainer` 渲染 `stylePanelCard` 挂载处，将 `stylePanelCard` 本身的 `.padding(.horizontal, 8)`、`.padding(.vertical, 8)` 保留在 `DrawingShieldFrameKey.self` 测量之后，再计算 `singlePaneTopClearance = (!usesHorizontalSideDock && stylePanelPosition == .top && engine.paneMode != .dual) ? singlePanePeriodBarHeight : 0`，并在最外侧（`.padding(.vertical, 8)` 之后，绝不在测量链之前）追加 `.padding(.top, singlePaneTopClearance)`。
     - 原理：`ChartPanelsContainer` 外层 `VStack` 顶部含 `SinglePanePeriodBar`，外层 `.overlay(alignment: .top)` 会从 `SinglePanePeriodBar` 顶边算起；追加外侧透明 `.padding(.top, singlePaneTopClearance)` 使卡片下移到周期条下方，同时由于在 `DrawingShieldFrameKey` 与 `.onGeometryChange` 之后，透明间距绝不写入 `shield`，且满足 `DrawingStylePanelSourceGuardTests.callSiteMeasuresBeforePadding`。
   - **手动切换协调**：用户点击 `⇅` / `⇄` 仅更新 `stylePanelPosition` / `landscapeStylePanelSide` 并触发 `syncPanelShields()` + `.task(id:)` 立即重算盾；下次仅在未受盾遮挡的图表有效点击或拖拽完成后，按新坐标 + 24pt 滞回判据平滑避让，不锁死手动切换也不震荡。

### 4.2 需求二：画线模式下防误触竖滑切周期与未完成草稿保护
1. **`GestureClassifiers.swift`（保持 `drawingMode` 无关）**：
   - 新增公开值类型：
     ```swift
     public struct VerticalPeriodSwipePolicy: Equatable, Sendable {
         public let minVerticalDistance: CGFloat
         public let verticalDominanceRatio: CGFloat
         public let allowShortFlick: Bool
         public let allowMidStrokeTrigger: Bool
         public let allowInteractiveVerticalDrag: Bool

         public static let standard = VerticalPeriodSwipePolicy(
             minVerticalDistance: verticalSwitchThreshold, // 36
             verticalDominanceRatio: 0,
             allowShortFlick: true,
             allowMidStrokeTrigger: true,
             allowInteractiveVerticalDrag: true
         )
         public static let guarded = VerticalPeriodSwipePolicy(
             minVerticalDistance: 72,
             verticalDominanceRatio: 1.8,
             allowShortFlick: false,
             allowMidStrokeTrigger: false,
             allowInteractiveVerticalDrag: false
         )
     }
     ```
   - 新增 `shouldCommitVerticalPeriodSwipe(translation: CGPoint, velocityY: CGFloat, policy: VerticalPeriodSwipePolicy = .standard) -> Bool`：
     - 校验 `translation.x.isFinite && translation.y.isFinite && velocityY.isFinite`；
     - 若 `policy.verticalDominanceRatio > 0`，要求 `abs(translation.y) > abs(translation.x) * policy.verticalDominanceRatio`；
     - 若 `abs(translation.y) >= policy.minVerticalDistance`，返回 `true`；
     - 否则仅当 `policy.allowShortFlick` 为 `true` 时回退同向高速轻拂判定（`>= 16pt` 且 `>= 420pt/s` 且同号）。
   - `shouldCommitVerticalPeriodSwipe(translationY: CGFloat, velocityY: CGFloat) -> Bool` 保留并透传 `translation: CGPoint(x: 0, y: translationY), policy: .standard`。
   - `singlePanStep(..., verticalSwipePolicy: VerticalPeriodSwipePolicy = .standard)`：
     - `let effectiveInteractive = enableInteractiveVerticalDrag && verticalSwipePolicy.allowInteractiveVerticalDrag`
     - `let effectiveMidStroke = enableMidStrokeVerticalSwipe && verticalSwipePolicy.allowMidStrokeTrigger`
     - `.ended` 走 `shouldCommitVerticalPeriodSwipe(translation: cumulative, velocityY: velocityY, policy: verticalSwipePolicy)`。
     - 本文件绝不引入任何画线状态词，完全通过纯策略参数表达，与水平平移解耦，守卫 `DrawingGestureSourceGuardTests.noTakeoverPathInClassifiers` 全绿。

2. **`ChartGestureArbiter.swift`（满足 `singlePanHandlerIsDrawingAgnostic`）**：
   - 新增注入闭包 `public var verticalPeriodSwipePolicyProvider: (() -> VerticalPeriodSwipePolicy)?`（未注入默认 `.standard`）。
   - `handleSinglePanForTesting` 与 `supersedeSinglePanForMultitouch` 读取 `let swipePolicy = verticalPeriodSwipePolicyProvider?() ?? .standard`，透传 `verticalSwipePolicy: swipePolicy`（并门控 `enableInteractiveVerticalDrag: interactiveEnabled && swipePolicy.allowInteractiveVerticalDrag`）。
   - `handleSinglePan`..`handleTwoFingerPan` 切片内零 `drawingMode` 标识符。

3. **`DrawingEditRouter.swift` & `TrainingEngine.swift`**：
   - `DrawingEditRouter` 新增：
     - `static func hasUnfinishedDraft(engine: TrainingEngine) -> Bool`：返回 `s.drawingModeActive && (s.isPolylineDraftActive || !s.pendingAnchors.isEmpty)`。
     - `static func canFinishUnfinishedDraftForPeriodSwitch(engine: TrainingEngine) -> Bool`：返回 `canFinishPolylineDraft(engine: engine)`（仅折线且当前锚数 `>= 2` 且非拖拽中时返回 `true`；其余诸如单锚半成品不支持直接成图，仅提供「放弃草稿并切换 / 取消」）。
   - `TrainingEngine` 新增只读边界查询 `public func canSwitchPeriodCombo(direction: PeriodDirection) -> Bool`：直接复用既有只读 `previewPanelStatesAfterStep(direction) != nil`（避免第三份边界逻辑拷贝，见 Spec Review M3），且不修改 `switchPeriodCombo` 原有内联 D31 切片。另新增只读查询 `public func canSelectSinglePanePeriod(_ target: Period) -> Bool`（复用 `selectSinglePanePeriod` 的可用性与 `resolvedSinglePanePair` 判据，供单屏切周期拦截前校验，见 M5）。

4. **`ChartContainerView.swift` & `TrainingView.swift`（消费侧草稿拦截闭环）**：
   - `ChartContainerView.Coordinator.attach(to:)` 中配置 `arbiter.verticalPeriodSwipePolicyProvider = { [weak self] in guard let self, let engine = self.engine else { return .standard }; return self.isDrawing(engine: engine) ? .guarded : .standard }`。
   - 新增 `var onRequestPeriodSwitch: ((PeriodDirection, SwipeDirection?, CGFloat) -> Bool)?`（从 `ChartContainerView` → `Coordinator` 透传；返回 `true` 表示已被外层拦截弹窗接管）。
   - 在 `arbiter.onVerticalSwipe` 中，先计算 `let dir = periodDirection(for: swipe)` 与 `let velocityY = self.arbiter.lastVerticalSwipeVelocityY`；若 `onRequestPeriodSwitch?(dir, swipe, velocityY) == true`，则直接返回，不立即切周期。
   - `TrainingView` 定义内部枚举 `PendingDraftPeriodSwitch`（`.combo(direction: PeriodDirection, swipe: SwipeDirection?, velocityY: CGFloat)` | `.singlePane(Period)`）及状态 `@State private var pendingDraftPeriodSwitch: PendingDraftPeriodSwitch? = nil`：
     - 统一入口 `requestPeriodSwitchIfNeeded(_ target: PendingDraftPeriodSwitch) -> Bool`：
       - 若为 `.combo` 且 `!engine.canSwitchPeriodCombo(direction: dir)` → 返回 `false`（让原有边界回弹逻辑正常运行，不误弹窗、不碰草稿）。
       - 若为 `.singlePane(let period)` 且 `!engine.canSelectSinglePanePeriod(period)` → 返回 `false`。
       - 若 `DrawingEditRouter.hasUnfinishedDraft(engine: engine)` 为 `true` → 调 `periodSwipeController.cancelTransition()`，保存 `pendingDraftPeriodSwitch = target`，返回 `true` 拦截切换。
       - 否则返回 `false` 立即执行切换（确认弹窗后回放 `.singlePane` 切换时同样执行 `tradeStrip = nil; drawingSettingsPresented = false; crosshairOwner = nil; engine.selectSinglePanePeriod(period); lifecycle.autosave(immediate: true)`，与直切口径一致）。
     - 接入全部 3 条画线态切周期通路：`ChartContainerView.onRequestPeriodSwitch`、`TrainingView.handleKeyboardShortcutAction` (`.switchPeriod`)、`ChartPanelsContainer.onSelectSinglePanePeriod`。
     - 将 `pendingDraftPeriodSwitch != nil` 纳入 `hasBlockingKeyboardModal`（弹窗期间锁定键盘快捷键防二次触发）；并在 `toggleDrawing()`、`drawingModeActive` `onChange` 与 `.onDisappear` 同步置 `pendingDraftPeriodSwitch = nil`。
     - `confirmationDialog("当前有未完成的划线草稿", ...)` 执行确认动作：
       - 「完成并切换」（仅 `DrawingEditRouter.canFinishUnfinishedDraftForPeriodSwitch(engine: engine)` 为真时挂载）：调用 `DrawingEditRouter.finishPolylineDraft(engine: engine)`，仅当返回 `true`（真正落库/提交成图）才执行保存的切周期动作；
       - 「放弃草稿并切换」（`.destructive`）：直接执行保存的切周期动作，由引擎 `restoreDrawingSessionAfterPeriodChange()` 自动清理 `discardPendingAnchors()`（满足 `DrawingGestureSourceGuardTests.periodChangeUsesDiscardNotCancel`）；
       - 「取消」（`.cancel`）：清空 `pendingDraftPeriodSwitch`，保留草稿所有锚点与回退栈完好无损。

### 4.3 需求三：iPad 横屏/宽屏画线底栏紧凑归组 + 左/右手对齐切换键
1. **`DrawingModeBar.swift` (`DrawingBottomBar`)**：
   - 新增入参（带默认兼容值，不破坏现有单测/预览调用）：
     - `var landscapeHandedness: LandscapeHandedness = .rightHanded`
     - `var onToggleLandscapeHandedness: (() -> Void)? = nil`
   - 新增内部计算属性 `private var usesHandednessCluster: Bool { isCompactLandscape || isSpaciousWidth }`。
   - 抽取三段复用控件（均不含 `"Button"` 子串，避免干扰源码守卫精确计数）：
     - `@ViewBuilder private var coreActions: some View`：`类型`、`🔒`、`🗑`、`↩`、`↪`、`(if showsHideKey { 隐藏/显示 Menu })`（共 `7` 处 `Button` 字面，内部**无 `Spacer()`**）；
     - `@ViewBuilder private var settingsKey: some View`：`⚙` 按钮（`1` 处 `Button` 字面）；
     - `@ViewBuilder private var compactCluster: some View`：`HStack(spacing: showsHideKey ? 4 : 6) { coreActions; settingsKey }`（紧邻聚合、内部**无 `Spacer()`**）。
   - 布局分支：
     - `usesHandednessCluster == true`（iPad 横屏/宽屏 ≥560pt 及 iPhone 横屏）：
       - 整行 `HStack(spacing: 8)`：`.rightHanded` 时 `[handednessToggleView] [Spacer(minLength: 12)] [compactCluster]`；`.leftHanded` 时 `[compactCluster] [Spacer(minLength: 12)] [handednessToggleView]`。
       - 外层 `.frame(maxWidth: .infinity)`（不再受 720pt 居中限制），确保左右对齐贴近安全区边缘，与 `PolylineDraftBottomBar` 视觉对齐。
     - `usesHandednessCluster == false`（iPhone 390/430pt 竖屏与 iPad 窄 Split View <560pt）：
       - 维持现有单行布局：`HStack(spacing: showsHideKey ? 4 : 6) { coreActions; Spacer(minLength: showsHideKey ? 0 : 4); settingsKey }`，**不渲染**左右手切换钮，确保 390pt 零挤压零溢出。
   - 固定高度修饰符 `.frame(height: BottomBarMetrics.height(isCompactLandscape: isCompactLandscape))` 与 `.padding(.bottom, isCompactLandscape ? max(0, bottomSafeInset) : 0)` 保持不变。

2. **`DrawingSettingsPopover.swift` & `TrainingView.swift`**：
   - `DrawingSettingsPopover` 新增 `var anchorLeading: Bool = false`，当为 `true` 时使用 `Alignment.bottomLeading` 与 `.padding(.leading, 12)`，否则保持 `.bottomTrailing` 与 `.padding(.trailing, 12)`。
   - `TrainingView` 向 `DrawingBottomBar` 传入 `landscapeHandedness` 与 `onToggleLandscapeHandedness`（切换 `@AppStorage("klineTrainer.landscapeHandedness")`），并向 `DrawingSettingsPopover` 传入 `anchorLeading: (layoutConfig.isCompactLandscape || layoutConfig.isSpaciousBottomBar) && landscapeHandedness == .leftHanded`。

---

## 5. 边界条件与风险控制

1. **草稿保护期间的外部切换与边界情况**：
   - 用户滑到最首/最末周期触发边界回弹：`canSwitchPeriodCombo` 为 `false`，不弹确认框、不清理草稿、保留回弹反馈。
   - 折线草稿处于「Q4=1A 回退至 0 锚」状态（`isPolylineDraftActive == true && pendingAnchors.isEmpty`）：`hasUnfinishedDraft == true`，`canFinishUnfinishedDraftForPeriodSwitch == false`，仅显示「放弃草稿并切换 / 取消」，避免误入空完成。
   - `finishPolylineDraft` 在极端无有效 `viewportMapper` 场景会按既定逻辑返回 `false`（其内部会清理 pending，属既有 fail-closed 行为），此时切勿继续触发周期切换，避免在未成图状态下误切周期。
   - **已知未拦截边界（M4 记录）**：`onReturnToDual`（单双屏切换）经 `returnToDualPane`/`applyReconciledPeriodPaneState` 重协调周期时仍走既有静默清理，不在 Q2 拍板的 3 条切周期通路范围内（`Plan` 阶段可视风险评估是否仅作文档界定或同步保护）。
2. **源码守卫耦合点**：
   - `DrawingInteractionUISourceGuardTests.bottomBarHasExactlyFiveKeys` 计算 `DrawingBottomBar` 片段内 `"Button"` 子串出现次数：将核心按钮拆分为 `coreActions`（`7` 处 `Button` 字面）与 `settingsKey`（`1` 处 `Button` 字面，属性名均不含 `"Button"` 子串）并由两个分支复用后，加上 `1` 次 `LandscapeHandednessToggleButton(` 调用，总计数精确为 `9`，同步更新该守卫断言验证 `9` 处、新增 `LandscapeHandednessToggleButton(` 与 `compactCluster` / `coreActions` 均无 `Spacer(`。
   - `DrawingStylePanelSourceGuardTests.callSiteMeasuresBeforePadding`：`singlePaneTopClearance` 必须严格放在 `.padding(.vertical, 8)` 之后，绝不破坏 `beforeMeasure` 不变式。

---

## 6. 验证矩阵

### 6.1 需求验收覆盖
- **R1**：
  - Host 单测（`TrainingLayoutMetricsTests`）：覆盖横屏单/双屏滞回、iPhone 竖屏双屏上下互避、iPad 竖屏双屏上下互避、iPhone & iPad 竖屏单屏 Y 轴滞回避让（含死区、NaN/0 边界与 `drawingModeActive == false`）、以及全端一致的 `shouldSuppressForLoupe`。
  - Catalyst UI/集成测试（`DrawingLoupeIntegrationTests`、`DrawingTapHitShieldTests`、`DrawingLayoutInvariantTests`）：验证 `notifyDrawingTouchIfUnshielded` 传回 `(panel, point, view.bounds.size)`、touch-down & 120Hz 拖拽 `.changed` 零刷新、提交后单屏与双屏竖屏位置切换且 `.pending` 立即收敛无残盾、单屏 `.top` 模式留出 `SinglePanePeriodBar` 高度不遮挡、`.onGeometryChange` 后 `shield` 零死区。
- **R2**：
  - Host 单测（`GestureClassifiersTests`、`SinglePanRouteTests` / `GestureRoutingTests` / `DrawingEditRouterTests` 及新增 arbiter 政策测试用例）：验证 `.standard` 与 `.guarded` 的距离/主导比/短轻拂/划中/实时拖拦截矩阵；验证 `ChartGestureArbiter` 通过 `verticalPeriodSwipePolicyProvider` 屏蔽划中与小斜拉同时保持水平平移 100% 畅通；验证 `DrawingGestureSourceGuardTests` 全绿；验证 `hasUnfinishedDraft`（折线 0/1/2+ 锚、非折线 1 锚）与 `canFinishUnfinishedDraftForPeriodSwitch`；验证 `canSwitchPeriodCombo` 与 `canSelectSinglePanePeriod` 边界行为。
  - Catalyst 集成测试：验证草稿态触发竖滑被 `onRequestPeriodSwitch` 拦截并保留锚点，「完成并切换」「放弃草稿并切换」「取消」三条路径全闭环。
- **R3**：
  - Catalyst 真渲染与源码守卫（`DrawingBottomBarHeightTests`、`DrawingInteractionUISourceGuardTests`、`TrainingViewShellSourceGuardTests`）：验证 iPhone 390pt/430pt 与 iPad 窄分屏/宽屏/横屏下 `DrawingBottomBar` 与其他三底栏等高（`<= 0.5pt`）且不压缩/溢出；验证紧凑归组零内部 `Spacer()`、左右手对齐与 `DrawingSettingsPopover` `.bottomLeading`/`.bottomTrailing` 锚点。

### 6.2 必跑交付门禁命令
1. `swift test --package-path ios/Contracts`（macOS host 全部单元测试与源码守卫）
2. Mac Catalyst 全量 `xcodebuild test`
3. 同步并验证 `.github/scripts/catalyst-gate.sh`（`GATE PASS`，`Sources/` 零警告）与 `.github/scripts/catalyst-gate.test.sh`
4. `xcodebuild build`：`generic/platform=iOS Simulator` 与目标 iPad Simulator（验证 iOS 17.6 部署兼容与无未守卫 iOS 18 API）
5. 独立对抗 Pre-PR Review（按 `review-routing`）并记录 `FINAL_SHA`，开 PR 验证 GitHub 必过 CI 全绿。

---

## 7. 持久化项目状态与 Work Packages（`workflow-routing` §6）

- **Task ID**: `drawing-ux-dodge-swipe-guard-bar-handedness`（本地非入库快照：`.agc/tasks/drawing-ux-dodge-swipe-guard-bar-handedness.json`，禁止 commit）。
- **Branch**: `feat/drawing-ux-dodge-swipe-guard-bar-handedness`（base `origin/main` `d593b20d9fc0baeb3b688f3b9f8b4af377cc0b64`）。
- **Work Packages**：
  - **WP1（R1 — 全端样式面板自动避让与全端放大镜压制）**：`TrainingLayoutMetrics.swift` + `ChartContainerView.swift` + `TrainingView.swift` + 单测/Catalyst 回归。
  - **WP2（R2 — 画线防误触竖滑策略与未完成草稿拦截保护）**：`GestureClassifiers.swift` + `ChartGestureArbiter.swift` + `DrawingEditRouter.swift` + `TrainingEngine.swift` + `ChartContainerView.swift` + `TrainingView.swift` + 单测/Catalyst 回归。
  - **WP3（R3 — iPad 横屏/宽屏画线底栏紧凑归组与左右手切换）**：`DrawingModeBar.swift` + `DrawingSettingsPopover.swift` + `TrainingView.swift` + 源码守卫与 Catalyst 等高/布局测试。
  - **WP4（全量验证、Catalyst 门禁基线、独立 Pre-PR 评审与 PR CI 交付）**：host + Catalyst + iOS/iPad Simulator 构建 + 门禁脚本 + Pre-PR Review + PR。
- **当前状态**：Spec 编写完成，待独立 Spec Review (L2) 与 Formal Plan (`writing-plans`) + Plan Review (L2)。

### Spec Review Ledger（`review-routing` §5）
```text
Review: Spec Review / docs/superpowers/specs/2026-12-13-drawing-ux-dodge-swipe-guard-bar-handedness-design.md
Tier: L2 (Deep)
Reviewer requested: omp / opencode-go / glm-5.3 / high
Runtime observed: provider=opencode-go, model=glm-5.3, stopReason=stop, tools=[read:28, glob:4, grep:20]; server-side effort not separately emitted in JSONL
Reason: W3 Spec Review gate across gesture arbitration, 120Hz dodge timing, draft guard, and multi-device bottom bars
Outcome: PASS
Rounds: 1 / 3 / 6
Failed invocations: 0
Fallback / escalation: none
Budget extensions: none
Unresolved blockers: none
```
- **Non-blocking findings disposition (incorporated for Plan stage)**:
  - **M1 (Minor)**: Corrected §5.1 description of `finishPolylineDraft` `viewportMapper == nil` fail-closed path (fixed in spec).
  - **M2 (Minor)**: Replaced non-existent `ChartGestureArbiterTests` name with actual test files (`SinglePanRouteTests` / `GestureRoutingTests` / `DrawingEditRouterTests`) + explicit new arbiter policy coverage.
  - **M3 (Minor)**: `canSwitchPeriodCombo` delegates to `previewPanelStatesAfterStep(direction) != nil` instead of duplicating boundary logic.
  - **M4 (Minor)**: Documented `onReturnToDual` pane-toggle reconciliation as outside Q2's 3 period-switch trigger paths (assess in Plan stage).
  - **M5 (Minor)**: Specified `canSelectSinglePanePeriod(_:)` read-only query and `lifecycle.autosave(immediate: true)` parity on confirmed `.singlePane` switch.
  - **S1 (Suggestion)**: Add Catalyst visual/frame check for left-handed `DrawingSettingsPopover` `.bottomLeading` placement relative to `⚙` button.
