# D1.6.2 横屏双屏画线工具自动左右避让 + 切周期竖滑动效实验室与文华式手感深度打磨 — 设计规范（Spec）

- **日期**: 2026-12-09
- **分支**: `feat/d16-2-dual-dodge-and-swipe-feel`
- **基线**: `origin/main` (`2103d85df2e7a58769dd222a281592d19fef73c4`, PR #279 D1.6.1)
- **工作流等级**: W3 — Full Governance (`workflow-routing`: Spec + L2 Spec Review -> Plan + L2 Plan Review -> TDD Implementation -> Verification-before-completion -> L2 Pre-PR Review -> PR)

---

## 0. 冻结边界与不变量（Invariants）

1. **禁止修改边界**：
   - 不触碰 `backend/` 下任何文件；
   - 不修改 `CONTRACT_VERSION`；
   - 不修改冻结契约文档（`docs/governance/m01-*`、`m04-*`、`m05-*`）。
2. **盲测防剧透与交易不变量**：
   - 保持 `TrainingTopBarContent.stockNameDisplay` 在非 `Review` 阶段的遮蔽行为；
   - 保持画线迁移、买卖/平仓结算、时间旅行快照与既有手势仲裁边界不受回归。
3. **既有架构与源码守卫不变量**：
   - `ChartGestureArbiter.handleSinglePan..handleTwoFingerPan` 禁止引用 `drawingMode` 或 `panPolicyInDrawingMode`；
   - `PeriodSwipeTransitionController()` 保持零参初始化，全部内部动画状态保持 `@ObservationIgnored`（动画与实时拖拽 `.changed` 过程中零 `@Observable` / SwiftUI `@State` 视图树失效重绘）；
   - 保留 `PeriodSwipeTransitionLayout.defaultDuration (0.165)`、`flickDurationFloor (0.145)`、`flickDurationCeiling (0.170)`、`defaultBounceDuration (0.24)`、`timingControlPoints` 及无预设参数老签名不变，确保既有 `PeriodSwipeTransitionLayoutTests` / `PeriodSwipeTransitionUIKitTests` 锁定的基准回归契约严格成立；
   - `TrainingView.stylePanelWillBeVisible`（受多个源码守卫测试套件共同保护）与 `syncPanelShields()` 保持不变；放大镜遮避仍沿用既有的挂载态透明/禁点 + `ChartPanelsContainer.refreshShields()`（通过 `stylePanelVisible && !suppressStylePanelForLoupe` + `.task(id: suppressStylePanelForLoupe)`）的 fail-closed 几何收敛机制，绝不使用 `settleWithNoShields`。

---

## 1. 横屏左右双屏画线工具面板自动左右避让（Part 1）

### 1.1 问题定位与目标态

当前 D1.6.1 仅在 `isCompactLandscape && engine.paneMode == .single` 下触发 `DrawingStylePanelLayout.autoDodgedDockSide(...)` 与放大镜互斥隐藏 `suppressStylePanelForLoupe`：
- `ChartContainerView` 当前的 `onDrawingTouchPoint: ((CGPoint, CGFloat) -> Void)?` 未携带 `PanelId`；
- `TrainingView.handleSinglePaneDrawingTouch(at:panelWidth:)` 因 `guard case .single = engine.paneMode` 在双屏下直接返回；
- `suppressStylePanelForLoupe`（`TrainingView.swift:1041-1043`）仅在 `engine.paneMode != .dual` 时成立，双屏画线开启对侧放大镜时无法隐藏同侧的 `DrawingStylePanel`。

D1.6.2 将跨文件签名 `onDrawingTouchPoint` 升级为 `((PanelId, CGPoint, CGFloat) -> Void)?`（更新 `ChartContainerView` 与 `TrainingView` 调用契约），并将横屏单屏与横屏左右双屏纳入同一面板容器坐标系模型：
- 坐标系定义在 `ChartPanelsContainer` 的双屏容器本身（不含安全区左右内边距 `horizontalLeadingInset` / `horizontalTrailingInset`），因此等分左右双屏容器的中心线始终严格与两屏 `Divider` 重合，不受刘海/灵动岛非对称缩进干扰；
- 手指触碰左屏（`.upper`）区域时面板自动停靠 `.trailing`；触碰右屏（`.lower`）区域时自动停靠 `.leading`；
- 保留 `⇄` (`onTogglePosition`) 手动最左/最右切换（`.easeInOut(duration: 0.18)` 平滑动画）；
- 放大镜激活期间保持面板透明禁点隐藏，松手即恢复；任意停靠边变化或放大镜显隐变化均完整收敛左右双屏 `DrawingShield`。

### 1.2 纯逻辑设计（`DrawingStylePanelLayout` in `TrainingLayoutMetrics.swift`）

1. **`containerTouchMetrics(...)`**
   ```swift
   public static func containerTouchMetrics(
       panel: PanelId,
       touchXInPanel: CGFloat,
       panelWidth: CGFloat,
       containerWidth: CGFloat? = nil,
       paneMode: PaneDisplayMode,
       dualPaneAxis: DualPaneLayoutAxis,
       upperPanelWidth: CGFloat? = nil,
       dividerWidth: CGFloat = 1
   ) -> (touchXInContainer: CGFloat, containerWidth: CGFloat)?
   ```
   - 若 `touchXInPanel` 或 `panelWidth` 非有限或 `panelWidth <= 0`，返回 `nil`；
   - `.single`：返回 `(touchXInPanel, containerWidth ?? panelWidth)`（要求总宽有限且 `> 0`）；
   - `.dual` 且 `dualPaneAxis == .horizontal`：
     - 取有效分割线宽 `safeDivider = (dividerWidth.isFinite && dividerWidth >= 0) ? dividerWidth : 0`；
     - `leftWidth`：当 `panel == .upper` 时取 `panelWidth`，当 `panel == .lower` 时取 `upperPanelWidth`（若未传或非正有限数则退回等分假定 `panelWidth`）；
     - 换算容器横坐标：`.upper` 为 `touchXInPanel`，`.lower` 为 `leftWidth + safeDivider + touchXInPanel`；
     - 解析有效容器总宽 `resolvedContainerWidth`：若显式传入有限正 `containerWidth` 且不小于已观测到的局部宽则使用该值，否则在 `.upper` 下取 `panelWidth * 2 + safeDivider`、在 `.lower` 下取 `leftWidth + safeDivider + panelWidth`；
     - 返回 `(touchXInContainer, resolvedContainerWidth)`；
   - `.dual` 且 `dualPaneAxis == .vertical`：竖屏上下双屏不启用左右停靠避让，返回 `nil`。

2. **`resolvedLandscapeDockSide(...)`**
   ```swift
   public static func resolvedLandscapeDockSide(
       isCompactLandscape: Bool,
       drawingModeActive: Bool,
       panel: PanelId,
       touchXInPanel: CGFloat,
       panelWidth: CGFloat,
       containerWidth: CGFloat? = nil,
       paneMode: PaneDisplayMode,
       dualPaneAxis: DualPaneLayoutAxis,
       upperPanelWidth: CGFloat? = nil,
       dividerWidth: CGFloat = 1,
       currentSide: DrawingLandscapeDockSide,
       hysteresis: CGFloat = 24
   ) -> DrawingLandscapeDockSide
   ```
   - 若 `!isCompactLandscape || !drawingModeActive` 或 `containerTouchMetrics(...)` 返回 `nil`，直接返回 `currentSide`；
   - 否则调用既有的 `autoDodgedDockSide(touchXInContainer:containerWidth:currentSide:hysteresis:)`。

3. **`shouldSuppressForLoupe(...)`**
   ```swift
   public static func shouldSuppressForLoupe(
       isCompactLandscape: Bool,
       drawingModeActive: Bool,
       isLoupeActive: Bool,
       paneMode: PaneDisplayMode,
       dualPaneAxis: DualPaneLayoutAxis
   ) -> Bool
   ```
   - 返回 `isCompactLandscape && drawingModeActive && isLoupeActive && (paneMode == .single || dualPaneAxis == .horizontal)`；
   - 说明：在当前 `TrainingLayoutConfiguration.resolve` 下 `isCompactLandscape` 且 `.dual` 本就只会产生 `dualPaneAxis == .horizontal`，但显式检查可保证纯函数在任意直接调用传参下都不误伤竖屏双屏。

### 1.3 手动切换与自动避让协同规则

1. **手动 `⇄` 切换优先保底**：点击 `onTogglePosition` 在 `.leading` ↔ `.trailing` 之间手动切换 `landscapeStylePanelSide`，驱动 `.easeInOut(duration: 0.18)` 位移动画；点击控件本身受 `DrawingShield` 保护，不会触发图表的 `onDrawingTouchPoint`，因此切换后面板稳定停留在用户指定的一侧；
2. **下一次图表触碰按自动避让响应**：用户在图表未屏蔽区域发生下一次点击或拖动时，`ChartContainerView.notifyDrawingTouchIfUnshielded` 向 `TrainingView.handleLandscapeDrawingTouch(panel:at:panelWidth:)` 回调三元组 `(panelID, point, panelWidth)`，按双屏容器坐标与 `±24pt` 迟滞判定目标停靠侧：
   - 例如面板被手动切到 `.trailing` 且下一触碰在右屏超过中线 `+24pt`，面板切向 `.leading`；若下一触碰仍在左屏，则保持 `.trailing`；
   - 若手指贴近中线左右 `±24pt` 区间晃动，保持当前 `currentSide` 不抖动；
   - 若 `ChartPanelsContainer` 已测量 `upperPanelChartFrame.width` 与容器宽度，经回调传入避免非等分/边界帧误差。

### 1.4 放大镜互斥避让与防残影盾 fail-closed 收敛（统一机制）

严格沿用并扩展既有 `TrainingView` + `ChartPanelsContainer` 已验证的**挂载态隐藏 + 几何交集双写收敛机制**，不修改 `stylePanelWillBeVisible` 定义，也不在 `trainingObservedContent` 守卫链之外引入额外 `.onChange` 竞态：
1. **放大镜互斥显隐**：
   - `TrainingView` 通过 `DrawingStylePanelLayout.shouldSuppressForLoupe(...)` 计算 `suppressStylePanelForLoupe` 并传入 `ChartPanelsContainer`；
   - `ChartPanelsContainer` 对已挂载的 `DrawingStylePanel` 应用 `.opacity(suppressStylePanelForLoupe ? 0 : 1)` 与 `.allowsHitTesting(!suppressStylePanelForLoupe)`，激活放大镜期间面板视觉完全消失、不阻挡放大镜及触摸，松手 `isLoupeActive` 恢复 `false` 时面板立即原位恢复显示。
2. **防残影盾 fail-closed 收敛**：
   - 当手势或点击触发 `landscapeStylePanelSide` 改变时，`TrainingView` 已有的 `.onChange(of: landscapeStylePanelSide) { _, _ in syncPanelShields() }` 将 `.upper` / `.lower` 两面板均先置为 `.pending`（fail-closed）；随后 `DrawingShieldFrameKey` 与 `.task(id: landscapeStylePanelSide) { refreshShields() }` 触发 `DrawingShieldGeometry.resolveStyleShields(paneMode:stylePanelVisible:overlayFrame:upperFrame:lowerFrame:)`，按面板全局坐标系与左/右面板真实 `upperPanelChartFrame` / `lowerPanelChartFrame` 求交，旧半区因不再相交被显式置为 `.unshielded`，新半区收敛为精确遮挡矩形；
   - 当放大镜激活/松手触发 `suppressStylePanelForLoupe` 翻转时，`ChartPanelsContainer` 已有的 `.task(id: suppressStylePanelForLoupe) { refreshShields() }` 自动调用 `resolveStyleShields(..., stylePanelVisible: stylePanelVisible && !suppressStylePanelForLoupe, ...)`：
     - 激活放大镜时，`stylePanelVisible && !suppressStylePanelForLoupe == false`，分支 `case .clearAll:` 立即调用 `engine.drawingSession.clearAllShields()`，左右双屏无残余死条；
     - 松手恢复显示时，分支恢复并用缓存的最新 `stylePanelChartFrame` 与左右面板框重新收敛盾牌。
   - **单一可信源保证**：所有盾牌写入仍由 `syncPanelShields()`（生命周期 `.pending`/`.clearAll`）与 `ChartPanelsContainer.refreshShields()`（几何收敛 + `.task(id:)`）协同完成，100% 满足 §0.3 与既有 `DrawingStylePanelSourceGuardTests`。

---

## 2. 上滑/下滑切周期动效实验室与文华式手感深度打磨（Part 2）

### 2.1 问题根因与总体方案

既有实现存在三大体感瓶颈：
1. **单指竖滑“拖时不动、松手才跳”**：`GestureClassifiers.singlePanStep` 进入 `.verticalRejected` 后 `.changed` 阶段静默，直到 `.ended` 才一次性提交；
2. **默认切换过快且缺少从容减速/层次感**：`0.165s` 快切让人眼来不及看清上一周期与下一周期的交替衔接；
3. **底层渲染管线与微交互细节缺失**：高精度 offscreen 渲染带宽开销大、切换期间缺少只读预览态管线、连续快滑与边界回弹缺乏顺滑打断与触觉卡点。

### 2.2 「切周期动效实验室」配置与持久化（`PeriodSwipeFeelConfig.swift`）

1. **`PeriodSwipePreset: String, CaseIterable, Codable, Sendable`**（5 套方案）：
   - `baseline`（方案 1｜现网基准）：`0.165s`（flick 缩至 `0.145s`），曲线 `(0.25, 0.46, 0.45, 0.94)`，回弹 `0.24s`。**作为严格对照组，固定免除速度倍率与触觉反馈（始终静音、始终保持现网原始节奏）**；
   - `wenhuaSteady`（方案 2｜文华稳重慢滑，**默认方案**）：`1.0x` 基础时长 `0.30s`（轻度高速甩动下限 `0.28s`，上限 `0.32s`），`easeOutQuint` 曲线 `(0.22, 1.0, 0.36, 1.0)`；
   - `dampedSpring`（方案 3｜柔和阻尼弹簧）：`1.0x` 目标稳定时长 `0.39s`（区间 `0.36s–0.42s`），采用真实 `CASpringAnimation`（`mass = 1.0`，阻尼比 `ζ = 0.92`，将手势甩动初速度映射为限幅归一化 `initialVelocity`）实现从容加速与柔和落位；
   - `interactiveDrag`（方案 4｜实时跟手交互拖拽）：手势 `.changed` 阶段实时联动传送带位移、支持方向反转及首尾边界 `RubberBand.damp` 阻尼拉扯，松手后按物理判定提交或回弹；
   - `parallaxLayered`（方案 5｜微视差层叠 + 触觉卡点）：`1.0x` 基础时长 `0.32s`（区间 `0.30s–0.35s`），`easeOutQuart` 曲线 `(0.16, 1.0, 0.30, 1.0)`；离场层按 `0.38×` 慢退并叠加渐暗遮罩（`alpha: 0 -> 0.22`），进场层按 `1.0×` 覆盖顶入并带有柔和侧缘阴影与 `1px` 分隔亮/暗边线。

2. **`PeriodSwipeSpeedScale: String, CaseIterable, Codable, Sendable`**（全局时长倍率乘数，`baseline` 方案固定豁免）：
   - `standard1x`（`"1.0"` -> `1.0`，展示标签「1.0x 标准（默认）」）
   - `slower135x`（`"1.35"` -> `1.35`，展示标签「1.35x 很慢」）
   - `ultraSlow17x`（`"1.7"` -> `1.7`，展示标签「1.7x 超慢」）

3. **`PeriodSwipeLabPreferences`**（`UserDefaults` 持久化与校验）：
   - Keys（供 SwiftUI `@AppStorage` 双向绑定，切换零重启即刻生效）：
     - `"d16.2.periodSwipe.preset"`（默认 `.wenhuaSteady`）
     - `"d16.2.periodSwipe.speedScale"`（默认 `.standard1x`）
     - `"d16.2.periodSwipe.hapticsEnabled"`（默认 `true`）
   - 若读到未识别 rawValue，回退默认值；支持传入隔离 `UserDefaults(suiteName:)` 供无污染单测。
   - **触觉门控规则**：`effectiveHapticsEnabled = config.hapticsEnabled && config.preset != .baseline`。开启时在方案 2/3/4/5 的真实切换触发与首次触底回弹产生质感反馈；关闭 `hapticsEnabled` 后包含方案 5 在内的所有方案均静音；方案 1（`baseline`）永远静音。

### 2.3 Lab UI 入口（`PeriodSwipeLabSection.swift`）

1. 共享 SwiftUI Section 组件 `PeriodSwipeLabSection`（通过 `@AppStorage` 绑定上述三个 key）：
   - 5 套方案选择器（含一句话体感描述与编号 1–5）；
   - 全局速度倍率分段器（`1.0x` / `1.35x` / `1.7x`，选 `现网基准` 时显示说明“对照组固定现网 0.165s 节奏”）；
   - 触觉反馈开关（选 `现网基准` 时显示对照组静音提示）；
   - 所有行遵守宿主 `Form` 的 `.environment(\.editMode, .constant(.active))` 约束，统一附带 `.moveDisabled(true).deleteDisabled(true)`。
2. 嵌入双入口：
   - **训练页周期快捷面板** `TrainingPeriodQuickSheet`；
   - **设置页周期与视图面板** `SettingsPeriodPaneView`。

### 2.4 手势实时跟手与消费者链路（方案 4 完整闭环）

为严格保证**拖拽过程中零 `@Observable` / SwiftUI `@State` 重绘**，定义如下完整非可观测端到端链路：

1. **纯手势分类器（`GestureClassifiers.swift`）**：
   - 新增 `public enum VerticalDragEmission: Equatable, Sendable`：
     - `case updated(translationY: CGFloat, velocityY: CGFloat)`
     - `case ended(translationY: CGFloat, velocityY: CGFloat)`
     - `case cancelled`
   - `SinglePanStep` 新增字段 `public let verticalDrag: VerticalDragEmission?`（默认初始化保持原有 4 字段调用源码兼容）；
   - `singlePanStep` 与 `singlePanSupersede` 增加可选参数 `enableInteractiveVerticalDrag: Bool = false`：
     - `.verticalRejected` 且 `enableInteractiveVerticalDrag == true` 时：
       - `.changed` 发射 `.updated(translationY: cumulative.y, velocityY: velocityY)`；
       - `.ended` 发射 `.ended(translationY: cumulative.y, velocityY: velocityY)`（且 `periodSwipe` 为 `nil` 防重复切周期）；
       - `.cancelled` 或多指 `singlePanSupersede` 打断 `.verticalRejected` 时发射 `.cancelled` 并归 `.idle`；
     - `enableInteractiveVerticalDrag == false` 时，行为与 D1.6.1 逐字节一致。

2. **手势仲裁器与图表容器（`ChartGestureArbiter.swift` + `ChartContainerView.swift`）**：
   - `ChartGestureArbiter` 新增：
     - `public var onVerticalDrag: ((VerticalDragEmission) -> Void)?`
     - `public var isInteractiveVerticalDragEnabled: (() -> Bool)?`（默认读取 `PeriodSwipeLabPreferences.currentConfig().preset == .interactiveDrag`，可被测试注入覆写）
   - `handleSinglePan` / `supersedeSinglePanForMultitouch` 仅传递 `enableInteractiveVerticalDrag` 给 `singlePanStep` / `singlePanSupersede`，并将非 nil `step.verticalDrag` 转发给 `onVerticalDrag`，**绝不引用 `drawingMode` 或 `panPolicyInDrawingMode`**（严守 `DrawingGestureSourceGuardTests`）。
   - 由 `ChartContainerView.Coordinator` 在注册 `arbiter` 时直接将 `arbiter.onVerticalDrag` 绑定至 `periodSwipeController?.handleVerticalDragEmission(_:engine:)`；在 `.changed` 期间直接调用 `PeriodSwipeTransitionController`（内部通过 `engine` 只读判定目标与边界），不改动任何 SwiftUI `@State` 或 `@Observable` 属性，也无需在 `ChartContainerView`/`TrainingView` 额外增设视图闭包属性。

3. **只读预览渲染与控制器/宿主视图 API（`TrainingEngine` + `RenderStateBuilder` + `PeriodSwipeTransitionController`）**：
   - **只读目标计算**：`TrainingEngine` 新增 `previewPanelStatesAfterStep(_ direction: PeriodDirection) -> (upper: PanelViewState, lower: PanelViewState)?`，纯基于 `SessionPeriodPlanner.stepSingle/stepDual` 与当前面板周期计算出临时 `PanelViewState` 副本，**零 engine 状态变异、零领域事件、零锚点破坏**；
   - **只读截图生成**：`RenderStateBuilder.make(...)` 增加可选参数 `panelStateOverride: PanelViewState? = nil`，`PeriodSwipeTransitionController` 新增 `registerPreviewSnapshotProvider(for panel: PanelId, owner: AnyObject? = nil, provider: @escaping (PeriodDirection) -> PanelSnapshot?)`（并在 `ChartContainerView.syncPeriodSwipeProvider()` 与 pre/post 同步注册，使用独立可复用离屏 `KLineView` 绘制，不触碰屏幕可见 `KLineView` 的渲染状态）；
   - **交互驱动接口（全 `@ObservationIgnored`）**：`PeriodSwipeTransitionController` 新增：
     - `handleVerticalDragEmission(_ emission: VerticalDragEmission, engine: TrainingEngine)`
     - `updateInteractiveDrag(translationY: CGFloat, velocityY: CGFloat, engine: TrainingEngine)`
     - `endInteractiveDrag(translationY: CGFloat, velocityY: CGFloat, engine: TrainingEngine)`
     - `cancelInteractiveDrag()`
   - 手指按下拖拽出首帧位移时：controller 按需懒抓取当前屏幕快照（作为离场/固定底）与候选方向目标快照（最多缓存 `.next`/`.prev` 共 2 个方向），并直接命令 `PeriodConveyorHostView` 创建无隐式动画的 `activeStrip`（随 `.changed` 直接修改 `layer.transform` / 视差位置，零 CALayer 动画阻塞、零 SwiftUI diff）。

4. **交互拖拽物理判决（`PeriodSwipeInteractivePhysics` 纯逻辑）**：
   - **首尾边界**：当拖动方向对应 `hasTarget == false` 时，使用缩小有效尺度后的既有公式 `RubberBand.damp(over: abs(translationY), dimension: max(containerHeight, 120) * 0.30)`（渐近线上限为 `0.30 * containerHeight`，正常单屏拉动通常柔和停在 `~0.12–0.18 * containerHeight`），且**松手永远不提交切换**（无视释放速度直接弹性回退到 `0`）；
   - **有目标时提交判决 (`shouldCommitRelease`)**：
     - 设当前净拖动方向对应的正向标量位移 `distance = abs(translationY)`、沿该方向的甩动速度为 `velocityAlongCandidate`（上拉为 `-velocityY`，下拉为 `+velocityY`）；
     - 提交切换条件：`containerHeight > 0` 且满足 `(distance / containerHeight >= 0.28 && velocityAlongCandidate >= -180)` OR `(velocityAlongCandidate >= 320 && distance >= 12)`；
     - 说明：上述阈值仅用于 `.interactiveDrag` 实时跟手松手判决；非交互方案 1/2/3/5 继续使用既有 `shouldCommitVerticalPeriodSwipe`（`36pt` / `420 pt/s`），避免快速甩动手感退化；若用户拖拽超过 28% 后反向往回甩（`velocityAlongCandidate < -180`），合理判为取消切换并回弹归位；
   - **提交/回弹收尾动画**：松手后，提交时先调 `commitPeriodChange()` 更新真实周期并在当前位置到目标终点之间执行剩余惯性动画（带入释放初速度），取消时平滑回退到 `y = 0` 再原子撤除覆盖层。

### 2.5 布局与宿主动画管线扩展（`PeriodSwipeTransitionLayout` + `PeriodConveyorHostView`）

1. **Timing Profile（`PeriodSwipeAnimationProfile`）**：
   - 将 `PeriodSwipeFeelConfig` 解析为：
     - `timingMode`: `.cubicBezier(c1x, c1y, c2x, c2y, duration)`（方案 1/2/5）或 `.spring(mass: 1.0, dampingRatio: 0.92, targetDuration: TimeInterval, maxNormalizedVelocity: 12.0)`（方案 3 & 方案 4 释放收尾）；
     - `parallax`: 可选 `PeriodSwipeParallaxSpec(outgoingTranslationFactor: 0.38, outgoingDimAlpha: 0.22, edgeShadowOpacity: 0.16, dividerLineWidth: 1.0)`（仅方案 5 启用）；
     - `bounceDuration`: 边界回弹时长（方案 1 为原 `0.24s`，非基准按缩放与柔和曲线计算）。
   - 向 `PeriodConveyorStripSpec`、`PeriodBoundaryBounceSpec`、`PeriodConveyorHorizontalDualStripSpec`、`PeriodConveyorHorizontalDualBounceSpec`（以及控制器执行方法）**仅以带默认值 `.baseline` 的扩展形式注入 `animationProfile`**，完整保留所有现网公开签名与默认常数值。
2. **弹簧提交动画（`CASpringAnimation`）**：
   - 在 `PeriodConveyorHostView.commitSlideAnimation(...)` 中，当 `timingMode` 为 `.spring(mass, dampingRatio, targetDuration, maxNormalizedVelocity)` 时构造 `CASpringAnimation(keyPath: "transform.translation.y")`：
     - 按 CoreAnimation 亚像素稳定判据推导无阻尼自然角频率：`ω0 = 8.0 / (dampingRatio * max(targetDuration, 0.12))`，进而解析 `stiffness = mass * ω0^2`、`damping = 2.0 * dampingRatio * sqrt(stiffness * mass)`（在 `targetDuration = 0.39s, ζ = 0.92` 下 `settlingDuration` 稳定落在 `~0.39s–0.40s`）；
     - 将手势垂直速度 `velocityY` 归一化除以位移距离并限幅到 `[-maxNormalizedVelocity, maxNormalizedVelocity]` 作为 `animation.initialVelocity`；
     - `CASpringAnimation` 继承自 `CABasicAnimation`，既具备真实物理阻尼弹簧落位，又自然兼容既有 `animation(forKey: "periodConveyorSlide") as? CABasicAnimation` 验证契约。
3. **微视差层叠（Scheme 5 渲染结构）**：
   - 相比普通平推把 `.outgoing` 与 `.incoming` 放入同一个平移容器，Scheme 5 创建上下两层宿主：底层为 `.outgoing` + 黑色渐暗遮罩 `dimView`（`alpha` 同步从 `0` 动画到 `0.22`，位移为 `0.38 * deltaY`），顶层为 `.incoming` + 边缘阴影与 `1px` 分割线（位移为 `1.0 * deltaY`）；两种布局（竖屏单/双屏、横屏单/双屏）统一支持该分层容器构建。

### 2.6 底层渲染、首帧快拍、无闪烁与快速连续打断优化

1. **首帧快速快照（`KLineView` + `ChartContainerView`）**：
   - `KLineView` 增加 `public private(set) var hasPendingDisplay: Bool = false`，覆写 `setNeedsDisplay()` / `setNeedsDisplay(_:)` 置 `true`，在 `draw(_:)` 完成后置 `false`；
   - `ChartContainerView.rasterizeKLineView(_:)` 将 `UIGraphicsImageRendererFormat.preferredRange` 固定为 `.standard`（将 P3 广色域 16-bit 离屏纹理体积减半，显著降低 iPhone 15 Pro Max 主线程与显存带宽尖峰）；若 `!view.hasPendingDisplay && view.layer.contents != nil && !view.bounds.isEmpty`，优先直接执行 `view.layer.render(in: ctx)` 免去隐式 offscreen commit stalls，仅在存在待刷内容或离屏重绘时回退同步 `view.draw(view.bounds)`（兼顾窗口外/headless 测试与真机零等待首帧）。
2. **零闪白撤除衔接**：
   - `PeriodConveyorHostView` 动画完成并在 `PeriodSwipeTransitionController.completeTransition(forToken:)` 验证 `token == generation` 后，使用 `CATransaction.begin(); CATransaction.setDisableActions(true); ...; CATransaction.commit()` 原子摘除 `activeStrip`，此时底层真实 `KLineView` 已经完成周期渲染与坐标/十字线同步且带不透明图表主题背景底色，避免露白。
3. **连续快速上下滑打断衔接**：
   - **非交互动画被打断**：若上一次动画仍在运行（`hostView` 持有未完成 `activeStrip`），捕获当前呈现层作为新的 `preSwitch` 起步底图，累加递增 `generation` 令牌使旧动画完成回调自动失效（仅最新 `completeTransition(forToken:)` 有权撤除叠层），无缝转向下一目标周期；
   - **交互模式被打断**：若收尾弹簧运行中被新手指下滑再次介入，立即以 `cancelAnimation()` 清除旧层并平滑接管最新偏移；若双指捏合缩放介入，通过 `singlePanSupersede` -> `onVerticalDrag(.cancelled)` -> `cancelInteractiveDrag()` 复原传送带。
4. **触觉反馈与四排版全验证**：
   - 在周期确认切换以及首次触达首/尾边界时由 `@MainActor` 轻量化调用 `UISelectionFeedbackGenerator` / `UIImpactFeedbackGenerator(style: .soft)`（受 `effectiveHapticsEnabled` 门控）；
   - 四种排版（竖屏单屏、竖屏上下双屏、横屏全屏单屏、横屏左右双屏）统一接入以上全套预设与底层优化，且不误伤单指横滑看盘、画线点选拖拽及双指缩放。

---

## 3. 验证与门禁计划

1. **平台无关 Swift Package 测试** (`swift test --package-path ios/Contracts`)：
   - `TrainingLayoutMetricsTests`：横屏单/双屏容器坐标转换、手动切换+下一次自动避让无抖动、`±24pt` 迟滞防抖、放大镜互斥、竖屏双屏不误触发；
   - `PeriodSwipeFeelConfigTests`：5 套 Preset 时长/曲线/弹簧/视差/触觉定义、3 档速度倍率（含 `baseline` 豁免）、`UserDefaults` 持久化与无效值回退、`PeriodSwipeInteractivePhysics` 阈值/反转/`RubberBand` 计算；
   - `GestureClassifiersTests` & `TrainingEnginePeriodPaneTests`：`VerticalDragEmission`、多指打断 `.cancelled`、`previewPanelStatesAfterStep` 无状态污染与 `RenderStateBuilder.make` 预览覆写。
2. **Mac Catalyst UIKit 测试与 CI Gate** (`xcodebuild test` + `catalyst-gate.test.sh` + `catalyst-gate.sh`)：
   - 新增唯一 ASCII 命名的 `#if canImport(UIKit)` 测试覆盖 Part 1 真机树屏蔽收敛与 Part 2 五套动效、四排版、零 `@Observable` 失效、Lab UI 承载；
   - 同步更新 `.github/scripts/catalyst-uikit-baseline.txt`、`catalyst-total-baseline.txt`、fixture 与 `catalyst-gate.test.sh`。
3. **iOS Simulator 构建验证**：`xcodebuild build ... -destination 'generic/platform=iOS Simulator'`。
4. **独立评审**：Spec -> L2 Spec Review -> Plan -> L2 Plan Review -> Pre-PR Review (L2)。

---

## 4. 独立规格评审记录（Independent Review Record — Spec）

- **Stage / Tier**: Spec / L2
- **Reviewer**: `go_glm53` (requested & observed: `opencode-go` / `glm-5.3`, effort `high`, `omp_review` `repository_read_only`)
- **Round 1 Verdict**: `FAIL`（3 MAJOR、4 MINOR、3 NOTE：定位出放大镜显隐与 `syncPanelShields()` 统一机制、Scheme 4 非 `@Observable` 消费端闭环、以及 `CASpringAnimation` 布局参数串联三项架构缺口）
- **Round 2 Verdict**: `PASS`（0 BLOCKER、0 MAJOR；核实 MAJOR-1/2/3 与 MINOR-1..4 已全部收口，附带的 3 条类型名 / `RubberBand` 渐近线 / `ω0` 公式 `MINOR` 已在本版同步修正）

