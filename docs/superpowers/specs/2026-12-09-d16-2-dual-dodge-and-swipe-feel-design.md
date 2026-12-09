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
   - `PeriodSwipeTransitionController()` 保持零参初始化，全部内部动画状态保持 `@ObservationIgnored`（动画过程中零 `@Observable` 视图树失效重绘）；
   - `TrainingView` 中的 `syncPanelShields()` 与核心生命周期 `.onChange` 顺序维持 fail-closed 语义（面板可见即 `setStylePanelVisible(true)`，不可见即 `clearAllShields()`，绝不使用 `settleWithNoShields`）。

---

## 1. 横屏左右双屏画线工具面板自动左右避让（Part 1）

### 1.1 问题定位与目标态

当前 D1.6.1 仅在 `isCompactLandscape && engine.paneMode == .single` 下触发 `DrawingStylePanelLayout.autoDodgedDockSide(...)` 与放大镜互斥隐藏 `suppressStylePanelForLoupe`。当进入横屏左右双屏（`isCompactLandscape && dualPaneAxis == .horizontal && engine.paneMode == .dual`）时：
- 左屏（`.upper`）或右屏（`.lower`）仅回调面板局部 `(point, panelWidth)`，且 `handleSinglePaneDrawingTouch` 因 `guard case .single = engine.paneMode` 直接返回；
- 放大镜激活时 `engine.paneMode != .dual` 为 `false`，面板不会被临时隐藏，导致对侧放大镜（`DrawingLoupeHostView`）与自动避让后的 `DrawingStylePanel` 重叠于同一对侧区域。

D1.6.2 要求将单屏与横屏左右双屏纳入统一容器坐标系模型：
- 左屏触控点换算至双屏容器左半区（`0 ..< leftWidth`），面板自动停靠容器最右 `.trailing`；
- 右屏触控点换算至双屏容器右半区（`leftWidth + dividerWidth ..< totalWidth`），面板自动停靠容器最左 `.leading`；
- 保留工具栏 `⇄` (`onTogglePosition`) 手动最左/最右切换（`.easeInOut(duration: 0.18)` 平滑位移）；
- 对侧放大镜激活期间同步隐藏样式面板，松手即恢复；
- 任意停靠边变化或放大镜隐藏状态变化均触发左右双面板 `DrawingShield` 完整 fail-closed 收敛更新。

### 1.2 纯逻辑设计（`DrawingStylePanelLayout` in `TrainingLayoutMetrics.swift`）

新增或扩展平台无关纯逻辑 API：

1. **`containerTouchMetrics(...)`**
   - 输入：`panel: ChartPanelID`、`touchXInPanel: CGFloat`、`panelWidth: CGFloat`、`paneMode: ChartPaneMode`、`dualPaneAxis: DualPaneLayoutAxis`、`upperPanelWidth: CGFloat?`、`dividerWidth: CGFloat = 1`
   - 输出：`(touchXInContainer: CGFloat, containerWidth: CGFloat)?`
   - 规则：
     - `.single`：直接返回 `(touchXInPanel, panelWidth)`（校验有限且 `panelWidth > 0`）；
     - `.dual` 且 `dualPaneAxis == .horizontal`：
       - 若调用方传入真实测量的 `upperPanelWidth`（来自 `ChartPanelsContainer` 已有的 `upperPaneRect` 或显式宽度）及容器总宽/面板宽度，`containerWidth = leftW + dividerWidth + rightW`（当右屏触发时 `leftW = upperPanelWidth ?? panelWidth`、`rightW = panelWidth`；当左屏触发时按等分或实测总宽计算：若未注入总宽则取 `panelWidth * 2 + dividerWidth`）；
       - `.upper`（左屏）：`touchXInContainer = touchXInPanel`；
       - `.lower`（右屏）：`touchXInContainer = leftW + dividerWidth + touchXInPanel`；
     - `.dual` 且 `dualPaneAxis == .vertical`（竖屏上下双屏）：不使用横屏左右停靠避让，返回 `nil`。

2. **`resolvedLandscapeDockSide(...)`**
   - 复用 `DrawingStylePanelLayout.autoDodgedDockSide(touchXInContainer:containerWidth:currentSide:hysteresis:)`（默认 `hysteresis = 24`）；
   - 当 `isCompactLandscape == true`、`drawingModeActive == true` 且 `(paneMode == .single || dualPaneAxis == .horizontal)` 时计算容器坐标并决定目标停靠边；否则维持 `currentSide`。

3. **`shouldSuppressForLoupe(...)`**
   - 规则：`isCompactLandscape && drawingModeActive && isLoupeActive && (paneMode == .single || dualPaneAxis == .horizontal)`；
   - 竖屏模式（上下双屏或单屏）面板原本停靠底部/顶部，不与横屏对侧放大镜模式混合。

### 1.3 手动切换与自动避让协同规则

1. **手动 `⇄` 切换优先保底**：点击 `onTogglePosition` 在 `.leading` ↔ `.trailing` 之间切换 `landscapeStylePanelSide`，伴随 `.easeInOut(duration: 0.18)` 动画；切换瞬间不触发任何虚假触控点重算，面板停留在用户指定的一侧；
2. **下一次图表触碰按自动避让响应**：当用户在任一图表面板（未命中盾牌屏蔽区的 `KLineView` 区域）产生下一次点击或拖动时，`onDrawingTouchPoint(panel, point, panelWidth)` 触发 `handleLandscapeDrawingTouch(...)`，按容器坐标 + 24pt 迟滞区决定是否切到对侧。由于手动切边后停靠区已生成对应 `DrawingShield`，手若继续落在安全工作区或按迟滞区跨过容器中心线（`midX ± 24pt`），不会发生来回抽搐；
3. **跨分界线迟滞**：双屏容器中心恰与两屏分隔线重合，`hysteresis = 24pt` 确保贴近分隔线左右 ±24pt 边界小幅晃动时面板保持当前侧稳定不抖动。

### 1.4 放大镜互斥避让与防残影盾 fail-closed 收敛

1. **放大镜互斥**：`TrainingView` 计算 `suppressStylePanelForLoupe = DrawingStylePanelLayout.shouldSuppressForLoupe(...)` 并传给 `ChartPanelsContainer`；激活期间 `stylePanelWillBeVisible` 变为 `false`，`DrawingStylePanel` 临时隐藏；松手 `isLoupeActive` 回 `false` 时立即按当前 `landscapeStylePanelSide` 恢复显示；
2. **防残影盾收敛**：
   - `DrawingStylePanel` 仅存在于单个活跃半区/顶边/底边停靠位置，`GeometryReader` 通过 `DrawingShieldFrameKey` 上报最新全局坐标后，由 `ChartPanelsContainer` 与各面板自身 `globalFrame` 求交更新左右面板各自的 `setShield(_:panel:)`（`.upper` 与 `.lower` 独立收敛）；
   - 当 `stylePanelWillBeVisible == false`（如放大镜激活隐藏面板、退出画线模式、多边形草图或文本编辑期间），`syncPanelShields()` 立即调用 `engine.drawingSession.clearAllShields()`；
   - 为避免破坏既有 `DrawingStylePanelSourceGuardTests` 的核心生命周期 `.onChange` 切片结构，新增的 `.onChange(of: suppressStylePanelForLoupe)` 挂在 `attachSecondaryObservers` 中统一调用 `syncPanelShields()`，确保左右停靠切换与放大镜显隐切换 100% 触发左右双屏盾牌收敛，消除旧半区残留死条。

---

## 2. 上滑/下滑切周期动效实验室与文华式手感深度打磨（Part 2）

### 2.1 问题根因与设计原则

既有实现存在三大体感瓶颈：
1. **单指竖滑“拖时不动、松手才跳”**：`GestureClassifiers.singlePanStep` 进入 `.verticalRejected` 后 `.changed` 阶段完全静默，直到 `.ended` 才发 `.periodSwipe`；
2. **默认切换过快、缺少减速与层次**：`defaultDuration = 0.165s`（高速甩动缩至 `0.145s`）搭配线性感较强的三阶曲线 `(0.25, 0.46, 0.45, 0.94)`，人眼难以看清上一周期滑出与下一周期顶入；
3. **真机流畅度细节**：切图与截图管线存在额外全尺寸/高精度栅格开销、叠加层撤除时若底层视图刚切周期未完成首帧易感知顿挫、无柔和触觉卡点、高速连续打断及触底回弹缺少物理跟手衔接。

### 2.2 「切周期动效实验室」配置与持久化模型（`PeriodSwipeFeelConfig.swift`）

创建平台无关纯 Swift 类型，全部持久化于 `UserDefaults.standard`：

1. **`PeriodSwipePreset: String, CaseIterable, Codable, Sendable`**（5 套方案）：
   - `baseline`（方案 1｜现网基准）：`0.165s`（flick 缩至 `0.145s`），曲线 `(0.25, 0.46, 0.45, 0.94)`，作为 A/B 对照组（强制静音触觉反馈，不叠加速度倍率或严格按基准参数执行：为了真实还原现网对照体验，`baseline` 固定以原版 `0.165s / 0.145s` 作为基准，仅非基准方案受或全方案按约定倍率缩放——明确约定：`baseline` 在 `1.0x` 下严格等于现网 `0.165s / 0.145s`；当用户切换全局速度倍率到 `1.35x / 1.7x` 时，`baseline` 保持原始对照常数不变，`preset != .baseline` 按倍率放慢，这样真机 A/B 对比“现网基准”永远不会被误调，规格明确可测试）；
   - `wenhuaSteady`（方案 2｜文华稳重慢滑，**新用户默认值**）：基础时长 `0.30s`（处于 `0.28s–0.32s` 区间，按速度倍率缩放，轻微高速甩动缩短幅度控制在 ≤ 8% 即最低 `~0.28s`），`easeOutQuint` 曲线 `(0.22, 1.0, 0.36, 1.0)`；
   - `dampedSpring`（方案 3｜柔和阻尼弹簧）：基础稳定参考时长 `0.39s`（`0.36s–0.42s`），`CASpringAnimation` 参数 `mass = 1.0`，阻尼比 `ζ ≈ 0.92`（无过冲/极微柔和落位），根据手势甩动初速度映射到 `CA` `initialVelocity` 并限幅防止过冲；
   - `interactiveDrag`（方案 4｜实时跟手交互拖拽）：手势 `.changed` 阶段实时联动传送带位移，支持往返反转、首尾边界 `RubberBand.damp` 阻尼拉扯；松手后按位移进度（`>= 0.28`）或释放速度（`|v| >= 320 pt/s`）判断提交切换或回弹回退，并使用阻尼弹簧/减速动画平滑收尾；
   - `parallaxLayered`（方案 5｜微视差层叠 + 触觉卡点）：基础时长 `0.32s`（`0.30s–0.35s`），`easeOutQuart` 曲线 `(0.16, 1.0, 0.30, 1.0)`；离场截图以 `0.38×` 慢速退场并叠加渐暗遮罩（alpha `0 -> 0.22`），进场截图覆盖在上层以 `1.0×` 完整平推顶入并附带柔和侧缘阴影与 `1px` 分隔亮/暗细线；切换触发与触底边界附加质感震动反馈。

2. **`PeriodSwipeSpeedScale: String, CaseIterable, Codable, Sendable`**：
   - `slow1x`（`1.0x 偏慢`，raw `"1.0"` -> 倍率 `1.0`）
   - `slower135x`（`1.35x 很慢`，raw `"1.35"` -> 倍率 `1.35`）
   - `ultraSlow17x`（`1.7x 超慢`，raw `"1.7"` -> 倍率 `1.7`）

3. **`PeriodSwipeLabPreferences`**（`UserDefaults` 读写封装，支持自定义注入 `UserDefaults` 用于无污染单测）：
   - Keys（供 SwiftUI `@AppStorage` 双向共享，切换即刻生效、零重启）：
     - `"d16.2.periodSwipe.preset"`（默认值 `wenhuaSteady`）
     - `"d16.2.periodSwipe.speedScale"`（默认值 `slow1x`）
     - `"d16.2.periodSwipe.hapticsEnabled"`（默认值 `true`）
   - 若外部或单元测试从旧存储读取无效枚举值，安全回退到默认值。

### 2.3 Lab UI 入口（`PeriodSwipeLabSection`）

1. 新建共享 SwiftUI Section 组件 `PeriodSwipeLabSection`：
   - **5 套动效方案选择**（Menu Picker / 分组单选列表，带副标题说明每套手感特征，包含“现网基准”“文华稳重慢滑”“柔和阻尼弹簧”“实时跟手拖拽”“微视差层叠”）；
   - **全局速度倍率分段选择器**：`1.0x 偏慢` / `1.35x 很慢` / `1.7x 超慢`（选 `现网基准` 时显示辅助提示“现网基准维持 0.165s 对照节奏”）；
   - **触觉卡点开关**：`Toggle("切周期与边界触觉反馈", ...)`（选 `现网基准` 时提示对照组静音）；
   - 遵循 `Form` 内 `.environment(\.editMode, .constant(.active))` 约束：所有行均加 `.moveDisabled(true).deleteDisabled(true)`。
2. 同时嵌入两个高频入口，改动立竿见影：
   - **训练页周期快捷菜单**：`TrainingPeriodQuickSheet`（点击顶部周期标签/计时按钮弹出，无需中断看盘直接切换体验）；
   - **设置页周期与视图面板**：`SettingsPeriodPaneView`。

### 2.4 手势实时跟手链路（Scheme 4 核心打通）

1. **纯手势状态机扩展（`GestureClassifiers.swift`）**：
   - 新增 `VerticalDragEmission: Equatable, Sendable`：
     - `case updated(translationY: CGFloat, velocityY: CGFloat)`
     - `case ended(translationY: CGFloat, velocityY: CGFloat)`
     - `case cancelled`
   - `SinglePanStep` 新增字段 `let verticalDrag: VerticalDragEmission?`（旧单测仅构造/断言既有字段或使用默认 `nil` 参数保留源码兼容）；
   - 当 `singlePanStep` 处于 `.verticalRejected` 时：
     - `.changed`：若 `enableInteractiveVerticalDrag == true`（默认可由 `ChartGestureArbiter` 根据当前预设是否为 `.interactiveDrag` 传入），发出 `.updated(translationY: cumulative.y, velocityY: velocityY)`；否则维持 `nil` 零回调开销；
     - `.ended`：若启用实时拖拽，发出 `.ended(translationY: cumulative.y, velocityY: velocityY)`（由物理控制器根据累计位移 + 末速度决定是否跨周期），同时 `periodSwipe` 为 `nil` 以防双重触发；未启用实时拖拽时仍沿用既有 `shouldCommitVerticalPeriodSwipe` 在 `.ended` 发 `periodSwipe`；
     - `.cancelled`：若处于 `.verticalRejected` 且启用实时拖拽，发出 `.cancelled`。
   - `singlePanSupersede`（双指接管打断单指竖滑）：新增 `enableInteractiveVerticalDrag: Bool = false` 参数；当从 `.verticalRejected` 被打断且启用实时拖拽时，额外发射 `.cancelled` 并归回 `.idle`，保证跟手传送带被双指缩放打断时立即平滑收尾复原，不留卡死遮罩。
   - **硬性守卫遵守**：`GestureClassifiers` 与 `ChartGestureArbiter.handleSinglePan..handleTwoFingerPan` 绝不读取 `drawingMode`；画线模式下手指落在图表面时若已由屏蔽盾或笔刷拦截自成一条，未拦截的常规单指竖滑按既有单指仲裁路由一致处理。

2. **交互拖拽物理判定（`PeriodSwipeInteractivePhysics` 纯逻辑结构体）**：
   - 纯函数确定：
     - `isNextBoundary` / `draggingDirection(for translationY: CGFloat)`：上拉（`translationY < 0`）对应下一周期（`.next` / 更大周期取决于既有 `periodDirection(for: .up)` 映射，严格与非交互切周期方向一致！），下拉对应反向；
     - 有目标周期时：主屏 `1:1` 随 `translationY` 位移，目标屏紧邻其上方/下方同步跟随；
     - 到达首/尾边界无下一周期时：使用既有 `RubberBand.damp(over:dimension:)` 生成渐进橡皮筋阻尼位移（最大拉扯上限约 `dimension * 0.24`），松手回弹零停顿；
     - **中途方向反转**：若同一拖拽手势从向上拉跨过 `0` 变成向下拉（且反方向有目标周期），无缝切换/复用反向预览截图，无须重新截图主图或撕裂状态；
     - **松手提交判决 (`shouldCommitRelease`)**：满足「`abs(effectiveTranslation) >= containerHeight * 0.28`」或「同向甩动速度 `abs(velocityY) >= 320` 且方向未反拉回原位超过阈限」即提交切换到目标周期并用剩余距离 + 初速度做顺滑惯性收尾；否则弹簧/减速滚回原点并撤销过渡，周期不变。

3. **只读预览渲染（零副作用生成目标周期快照）**：
   - `TrainingEngine.previewPanelStatesAfterStep(_ direction: PeriodDirection)`（仅在未实际切换周期时基于 `SessionPeriodPlanner` + 既有 `upperPanel` / `lowerPanel` 计算临时 `ChartPanelState` 副本与标题文字，不改动真实 `engine` 状态、不发领域事件、不破坏画线锚点与交易仓位）；
   - `RenderStateBuilder.make(...)` 增加可选只读覆写参数（如临时替换 `panelState` 计算目标周期 K 线数组与可见画线快照，默认 `nil` 完全兼容既有全部调用点）；
   - 仅当开启 `.interactiveDrag` 且拖出非零方向时按方向按需懒生成并缓存在本次手势会话中的“上一/下一方向目标面板截图”，最多 2 张离线轻量 `UIImage`，手势结束后立即释放。

### 2.5 渲染管线、流畅度与多排版对齐专项优化

1. **首帧快拍与零主线程毛刺（`KLineView` + `ChartContainerView`）**：
   - `KLineView` 维护轻量的 `private(set) var hasPendingDisplay: Bool = false`（仅 `setNeedsDisplay` 到下次 `draw(_:)` 完成期间为 `true`）；
   - 当无挂起重绘、图幅/可见态正常且存在实体层内容时，`rasterizeKLineView` 优先通过 `view.layer.render(in: ctx)`（不触发额外 CoreAnimation offscreen commit 等待）或高精度快速通路 + `UIGraphicsImageRendererFormat.preferredRange = .standard`（避免 iPhone 15 Pro Max ProMotion/P3 16-bit half-float 离屏纹理翻倍带宽开销，实测减半显存与合成压力）；当存在待刷新渲染时才调用 `drawHierarchy(in: bounds, afterScreenUpdates: true)` 确保首帧状态最新。
2. **零闪白撤除衔接**：
   - 在动画完成回调撤除 `PeriodConveyorOverlayView` 前，使用 `CATransaction` 禁用隐式动画并将底层真实 `KLineView` 的最新 `renderState` 同步到位并完成一次同步显示刷新；叠加层底色使用宿主当前图表主题底色遮罩或瞬时原子移除，避免露出白色窗口底导致“闪白”。
3. **连续快速上下滑打断恢复**：
   - 非交互模式（方案 1/2/3/5）：若上一个切周期动画尚未结束再次触发 `triggerTransition`，立即截取**当前正在呈现的合成叠加层**作为新起点继续连贯滑向下一目标周期，清理旧动画完成态标记（`transitionGeneration` 令牌严格防旧回调误删新遮罩）；
   - 交互模式（方案 4）：若松手收尾弹簧仍在运行中再次被单指按下竖滑，就地停下当前动画，以当前层偏移位置或新快照立刻无缝接入新交互，并在双指捏合触发 `supersedeSinglePanForMultitouch` 时强制清理并发射取消回调。
4. **边界回弹手感与触觉反馈（Haptics）**：
   - 非交互到达首/尾边界时，保留并按当前预设倍率与曲线润色三段微回弹（Scheme 2/3/5 更柔和，Scheme 1 保留原 `0.24s` 参数）；Scheme 5 与开启触觉的 Scheme 2/3/4 在「周期真正切换触发瞬间」及「首次触及首/尾边界瞬间」分别触发轻质感 `UIImpactFeedbackGenerator(style: .light / .soft)` 或 `UISelectionFeedbackGenerator()`（仅实体设备真机运行时生效，Catalyst / 测试环境优雅降级无副作用，`.baseline` 保持静音）。
5. **四种排版全覆盖验证**：
   - 竖屏单屏（单 `UIImageView` 垂直传送带）
   - 竖屏上下双屏（上下联动双面板垂直传送带）
   - 横屏全屏单屏（全宽单面板垂直传送带，避让顶部紧凑条）
   - 横屏左右双屏（`PeriodConveyorHorizontalDualStripSpec` / `BounceSpec` 左右双列各自同步竖直顶入，中心分割线保持稳定）

---

## 3. 验证与门禁计划

1. **平台无关 Swift Package 测试** (`swift test --package-path ios/Contracts`)：
   - `TrainingLayoutMetricsTests`：横屏单/双屏坐标转换、手动切换+下一次自动避让无抖动、放大镜互斥、竖屏不误触发；
   - `PeriodSwipeFeelConfigTests`：5 套 Preset 时长/曲线/弹簧/视差/触觉定义、3 档速度倍率（含 `baseline` 保持不变）、`UserDefaults` 持久化与无效值回退、`PeriodSwipeInteractivePhysics` 阈值与 `RubberBand` 计算；
   - `GestureClassifiersTests` & `TrainingEnginePeriodPaneTests`：`VerticalDragEmission`、打断取消、`previewPanelStatesAfterStep` 无状态污染与 `RenderStateBuilder.make` 预览覆写。
2. **Mac Catalyst UIKit 测试与 CI Gate** (`xcodebuild test` + `catalyst-gate.test.sh` + `catalyst-gate.sh`)：
   - 新增唯一 ASCII 命名的 `#if canImport(UIKit)` 测试覆盖 Part 1 真机树屏蔽收敛与 Part 2 五套动效、四排版、零 `@Observable` 失效、Lab UI 承载；
   - 同步更新 `.github/scripts/catalyst-uikit-baseline.txt`、`catalyst-total-baseline.txt`、fixture 与 `catalyst-gate.test.sh`。
3. **iOS Simulator 构建验证**：`xcodebuild build ... -destination 'generic/platform=iOS Simulator'`。
4. **独立评审**：Spec -> L2 Spec Review -> Plan -> L2 Plan Review -> Pre-PR Review (L2)。
