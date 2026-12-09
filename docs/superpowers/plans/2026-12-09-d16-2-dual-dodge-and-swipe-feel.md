# D1.6.2 横屏双屏画线工具自动左右避让 + 切周期竖滑动效实验室与文华式手感深度打磨 — 实施计划（Plan）

- **日期**: 2026-12-09
- **设计规范**: `docs/superpowers/specs/2026-12-09-d16-2-dual-dodge-and-swipe-feel-design.md`
- **目标分支**: `feat/d16-2-dual-dodge-and-swipe-feel`（基于 `origin/main` PR #279 `2103d85df2e7a58769dd222a281592d19fef73c4`）
- **方法论**: TDD（先写失败测试 -> 最小实现 -> 测试转绿）+ 分切片增量推进 + 完整 Catalyst Gate & Simulator 验证

---

## 1. 架构变更总览

### 受影响文件清单
1. **横屏双屏自动避让 & 放大镜互斥（Part 1）**
   - `ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingLayoutMetrics.swift`
   - `ios/Contracts/Sources/KlineTrainerContracts/Render/ChartContainerView.swift`（`onDrawingTouchPoint` 扩展为 `((PanelId, CGPoint, CGFloat) -> Void)?`）
   - `ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingView.swift`
   - 测试：`TrainingLayoutMetricsTests.swift`、`DrawingTapHitShieldTests.swift`
2. **切周期动效实验室配置、物理参数与扩展布局（Part 2A）**
   - 新增：`ios/Contracts/Sources/KlineTrainerContracts/ChartEngine/PeriodSwipeFeelConfig.swift`
   - 修改：`ios/Contracts/Sources/KlineTrainerContracts/ChartEngine/PeriodSwipeTransitionLayout.swift`
   - 新增测试：`ios/Contracts/Tests/KlineTrainerContractsTests/ChartEngine/PeriodSwipeFeelConfigTests.swift`
   - 补充测试：`ios/Contracts/Tests/KlineTrainerContractsTests/ChartEngine/PeriodSwipeTransitionLayoutTests.swift`
3. **单指竖滑实时拖拽链路与只读预览快照（Part 2B）**
   - `ios/Contracts/Sources/KlineTrainerContracts/ChartEngine/GestureClassifiers.swift`
   - `ios/Contracts/Sources/KlineTrainerContracts/ChartEngine/ChartGestureArbiter.swift`
   - `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingEngine.swift`
   - `ios/Contracts/Sources/KlineTrainerContracts/Render/RenderStateBuilder.swift`
   - 补充测试：`GestureClassifiersTests.swift`、`TrainingEnginePeriodPaneTests.swift`、`PublicGestureSurfaceTests.swift`
4. **5 套动效执行器、首帧快拍优化、四排版支持与触觉反馈（Part 2C）**
   - `ios/Contracts/Sources/KlineTrainerContracts/Render/KLineView.swift`
   - `ios/Contracts/Sources/KlineTrainerContracts/Render/ChartContainerView.swift`
   - `ios/Contracts/Sources/KlineTrainerContracts/UI/PeriodSwipeTransitionController.swift`
   - `ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingView.swift`
   - 补充测试：`ios/Contracts/Tests/KlineTrainerContractsTests/UI/PeriodSwipeTransitionUIKitTests.swift`
5. **切周期动效实验室 UI 入口（Part 2D）**
   - 新增：`ios/Contracts/Sources/KlineTrainerContracts/UI/PeriodSwipeLabSection.swift`
   - 修改：`ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingPeriodQuickSheet.swift`
   - 修改：`ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsPeriodPaneView.swift`
   - 补充测试：`PeriodSwipeTransitionUIKitTests.swift`（UIKit Hosting 验证）
6. **Catalyst Gate 基线与固件同步**
   - `.github/scripts/catalyst-uikit-baseline.txt`
   - `.github/scripts/catalyst-total-baseline.txt`
   - `.github/scripts/fixtures/pass-main-current.log`
   - `.github/scripts/fixtures/all-passed.tests.json`
   - `.github/scripts/catalyst-gate.test.sh`

---

## 2. 切片分解（TDD 顺序执行）

### Slice 1：横屏左右双屏画线工具自动避让 + 放大镜互斥 + 盾牌收敛
- **先行失败测试**：
  1. `TrainingLayoutMetricsTests.swift`（宿主单测）：
     - `D162ContainerTouchMetrics`：验证 `.single` 透传、`.dual + .horizontal` 下 `.upper`（左屏）与 `.lower`（右屏，含自定义 `upperPanelWidth` 与 `dividerWidth`）容器换算，以及 `.dual + .vertical` 返回 `nil`；
     - `D162ResolvedLandscapeDockSideDualPane`：左屏触碰 -> `.trailing`、右屏触碰 -> `.leading`、跨中线 `±24pt` 迟滞区防抖、手动切边后再触碰按自动避让响应且不抽搐；
     - `D162ShouldSuppressForLoupeDualAndVertical`：横屏单屏与横屏左右双屏在 `drawingModeActive && isLoupeActive` 时返回 `true`，竖屏上下双屏与非画线/未激活放大镜返回 `false`。
  2. `DrawingTapHitShieldTests.swift`（UIKit 宿主测试，唯一 ASCII 测试名如 `d162LandscapeDualPaneAutoDodgeAndLoupeShieldConvergence`）：
     - 验证横屏左右双屏宿主中通过 `TrainingView` / `ChartPanelsContainer` 左右停靠切换与 `suppressStylePanelForLoupe` 状态切换时，`DrawingSession.shield(for: .upper)` 与 `shield(for: .lower)` 按 fail-closed 正确收敛，旧侧不留死条。
- **最小实现**：
  1. `TrainingLayoutMetrics.swift`：在 `DrawingStylePanelLayout` 内实现 `containerTouchMetrics`、`resolvedLandscapeDockSide`、`shouldSuppressForLoupe`；
  2. `ChartContainerView.swift`：将 `onDrawingTouchPoint` 类型改为 `((PanelId, CGPoint, CGFloat) -> Void)?`，在 `notifyDrawingTouchIfUnshielded` 传入 `panelId`；
  3. `TrainingView.swift`：
     - 将 `handleSinglePaneDrawingTouch` 替换为 `handleLandscapeDrawingTouch(panel:at:panelWidth:upperPanelWidth:containerWidth:)`，使用 `resolvedLandscapeDockSide(...)` 更新 `landscapeStylePanelSide`；
     - 将 `suppressStylePanelForLoupe` 改为调用 `DrawingStylePanelLayout.shouldSuppressForLoupe(...)`；
     - `ChartPanelsContainer` 向 `upperPanel` / `lowerPanel` 传递容器测量宽（`upperPanelChartFrame?.width` 与容器总宽）供坐标精确换算，保持既有 `stylePanelWillBeVisible`、`syncPanelShields()`、`.opacity`/`.allowsHitTesting` 与 `.task(id: suppressStylePanelForLoupe)` 结构不动；
     - 检查 `DrawingStylePanelSourceGuardTests.swift` 全部字符串守卫条文保持 100% 通过。
- **验证命令**：`swift test --package-path ios/Contracts`

---

### Slice 2：PeriodSwipeFeelConfig（5 方案 + 3 倍率 + UserDefaults）与布局扩展
- **先行失败测试**：
  1. `PeriodSwipeFeelConfigTests.swift`：
     - 验证 `PeriodSwipePreset` 包含全部 5 个枚举值（`.baseline`、`.wenhuaSteady`、`.dampedSpring`、`.interactiveDrag`、`.parallaxLayered`）及默认值 `.wenhuaSteady`；
     - 验证 `PeriodSwipeSpeedScale`（`1.0` / `1.35` / `1.7`）作用于非基准预设并严格豁免 `.baseline`（始终保持 `0.165s` / `0.145s..0.170s` / `0.24s` 静音）；
     - 验证 `PeriodSwipeFeelConfig.animationProfile(velocityY:)` 输出各预设的时长区间、曲线控制点、Scheme 3 弹簧角频率 `ω0 = 4.0 / (0.92 * targetDuration)` -> `settlingDuration ∈ [0.34, 0.45]`、Scheme 5 视差参数，及 `effectiveHapticsEnabled` 门控；
     - 验证隔离 `UserDefaults(suiteName:)` 下 `PeriodSwipeLabPreferences` 读写一致及坏值自动回退默认值；
     - 验证 `PeriodSwipeInteractivePhysics`：边界 `RubberBand.damp(over:dimension: containerHeight * 0.30)` 软上限及“边界永不提交切换”、有目标 `>= 0.28 * height` 提交、反向甩回否定提交（`velocityAlongCandidate < -180`）、甩动快速提交（`>= 320 pt/s && distance >= 12`）。
  2. `PeriodSwipeTransitionLayoutTests.swift`：补充验证传入新 `animationProfile` 的 `makeStripSpec` / `makeBoundaryBounceSpec` / `makeHorizontalDual*` 工厂方法，同时保留原无参基准断言不变。
- **最小实现**：
  1. 新建 `PeriodSwipeFeelConfig.swift`：定义 `PeriodSwipePreset`、`PeriodSwipeSpeedScale`、`PeriodSwipeFeelConfig`、`PeriodSwipeLabPreferences`、`PeriodSwipeTimingMode`、`PeriodSwipeParallaxSpec`、`PeriodSwipeAnimationProfile`、`PeriodSwipeInteractivePhysics`；
  2. 更新 `PeriodSwipeTransitionLayout.swift`：保留所有既有常量与公开函数签名，新增默认 `.baseline` 的 `animationProfile` 属性与传参重载/默认值。
- **验证命令**：`swift test --package-path ios/Contracts`

---

### Slice 3：手势实时竖滑链路（Scheme 4）与只读目标周期预览渲染
- **先行失败测试**：
  1. `GestureClassifiersTests.swift`：
     - 验证 `enableInteractiveVerticalDrag == false`（默认）时 `.verticalRejected + .changed` 返回 `verticalDrag == nil`，与现网严格一致；
     - 验证 `enableInteractiveVerticalDrag == true` 时：`.verticalRejected` 阶段 `.changed` 发射 `.updated(translationY:velocityY:)`、`.ended` 发射 `.ended(translationY:velocityY:)`（且 `periodSwipe == nil`）、`.cancelled` 发射 `.cancelled`、多指 `singlePanSupersede` 打断 `.verticalRejected` 时发射 `.cancelled` 并归 `.idle`；
     - 验证单指横滑触发 `.horizontalActive` 时不发射 `verticalDrag`、零干扰画线与双指缩放。
  2. `TrainingEnginePeriodPaneTests.swift`：
     - 验证 `engine.previewPanelStatesAfterStep(.next / .previous)` 在单屏及双屏（含组合周期步进）下正确返回目标周期 `PanelViewState`，在边界返回 `nil`，且调用前后 `engine.upperPanel`、`engine.lowerPanel`、`tick`、`position`、`drawingSession` 完全未被修改；
     - 验证 `RenderStateBuilder.make(..., panelStateOverride:)` 使用覆写面板数据生成目标周期 `KLineRenderState` 而不污染原引擎面板数据。
  3. 确认 `DrawingGestureSourceGuardTests`（`handleSinglePan..handleTwoFingerPan` 不含 `drawingMode`）与 `PublicGestureSurfaceTests` 全绿。
- **最小实现**：
  1. `GestureClassifiers.swift`：添加 `VerticalDragEmission`、`SinglePanStep.verticalDrag`（默认值 `nil`），更新 `singlePanStep` 和 `singlePanSupersede`（`enableInteractiveVerticalDrag: Bool = false`）；
  2. `ChartGestureArbiter.swift`：添加 `onVerticalDrag: ((VerticalDragEmission) -> Void)?` 与 `isInteractiveVerticalDragEnabled: (() -> Bool)?`，在 `handleSinglePan` 及 `supersedeSinglePanForMultitouch` 中按上述纯逻辑透传；
  3. `TrainingEngine.swift`：实现只读方法 `previewPanelStatesAfterStep(_ direction: PeriodDirection) -> (upper: PanelViewState, lower: PanelViewState)?`（复用 `SessionPeriodPlanner`）；
  4. `RenderStateBuilder.swift`：增加可选参数 `panelStateOverride: PanelViewState? = nil` 并在构建 `RenderState` 前安全选用覆写副本。
- **验证命令**：`swift test --package-path ios/Contracts`

---

### Slice 4：5 方案动画引擎、首帧快拍、无闪烁撤除、四排版与触觉反馈
- **先行失败测试（`PeriodSwipeTransitionUIKitTests.swift`，全唯一 ASCII 测试名）**：
  - `testD162PresetBaselinePreservesExactTimingAndCurve`：Scheme 1 与现网基准 `0.165s` / `(0.25,0.46,0.45,0.94)` 完全一致；
  - `testD162PresetWenhuaSteadyAndSpeedMultipliers`：Scheme 2 `1.0x` 在 `[0.28, 0.32]`、`1.35x` / `1.7x` 比例准确、Scheme 1 不受倍率缩放；
  - `testD162PresetDampedSpringUsesCASpringAnimation`：Scheme 3 挂载真实 `CASpringAnimation`（同时仍满足 `as? CABasicAnimation`）且 `settlingDuration` 在 `[0.35, 0.45]`；
  - `testD162PresetParallaxLayeredBuildsDimScrimAndEdge`：Scheme 5 创建独立 outgoing + dim scrim (`alpha` > 0 -> `0.22`) 与 incoming 边线层；
  - `testD162InteractiveDragLiveOffsetReversalBoundaryRubberBandAndCancel`：Scheme 4 在 `.changed` 实时更新层位移（**零 `@Observable` 失效回调**）、中途反转方向、边界软橡皮筋不提交、达到阈值 `.ended` 提交切换、多指取消归位撤层；
  - `testD162AllFourLayoutsAndRapidInterruptSafety`：覆盖竖屏单屏、竖屏上下双屏、横屏单屏、横屏左右双屏四种排版及连续两次快速 `triggerTransition` 旧 `generation` token 防误删恢复；
  - `testD162HapticsGatingRespectsBaselineAndToggle`：验证触觉反馈触发门控（`.baseline` 静音、`hapticsEnabled == false` 静音）。
- **最小实现**：
  1. `KLineView.swift`：添加 `public private(set) var hasPendingDisplay: Bool = false`，在 `setNeedsDisplay()`/`setNeedsDisplay(_:)` 置 `true`，`draw(_:)` 完成后置 `false`；
  2. `ChartContainerView.swift`：
     - `rasterizeKLineView` 设 `format.preferredRange = .standard`，无挂起重绘优先走 `layer.render(in:)`，存在待刷更新时回落 `drawHierarchy(in: bounds, afterScreenUpdates: true)`；
     - 在 `syncPeriodSwipeProvider()` 一并注册 `registerPreviewSnapshotProvider`（使用可复用离屏 `KLineView` + `RenderStateBuilder.make(..., panelStateOverride:)` 只读出图）；
     - 接线 `arbiter.onVerticalDrag` 到 `ChartContainerView.onVerticalDrag`；
  3. `PeriodSwipeTransitionController.swift`：
     - 保持零参初始化与全 `@ObservationIgnored` 内部状态；
     - 接入 `PeriodSwipeFeelConfig` 读取/注入、`PeriodSwipeHapticsEngine` 封装（受 `effectiveHapticsEnabled` 门控）、`registerPreviewSnapshotProvider` 及按手势清理的两方向截图缓存；
     - 在 `PeriodConveyorHostView` 实现 `CASpringAnimation` 提交、Scheme 5 视差容器、Scheme 4 实时跟手容器构建及无隐式动画位移/惯性收尾、以及 `CATransaction.setDisableActions(true)` 原子撤除叠层；
     - 连续快切打断时若 `activeStrip` 存在则优先以 `activeStrip` 当前视觉快照承接过渡，并递增 `generation` 保护新动画；
  4. `TrainingView.swift`：将 `ChartPanelsContainer` / `ChartContainerView` 的 `onVerticalDrag` 接入 `periodSwipeController`（按当前 `engine.paneMode`、`dualPaneAxis`、`availableSessionPeriodOrder` 与 `periodDirection(for:)`），全程零 `@State` 写入。
- **验证命令**：`xcodebuild test ... Mac Catalyst`（针对 `PeriodSwipeTransitionUIKitTests`）

---

### Slice 5：「切周期动效实验室」UI 双入口（`PeriodSwipeLabSection`）与 Gate 同步
- **先行失败测试（`PeriodSwipeTransitionUIKitTests.swift`）**：
  - `testD162LabSectionRendersAndUpdatesUserDefaultsImmediately`：通过 `UIHostingController` 承载 `TrainingPeriodQuickSheet` / `SettingsPeriodPaneView` 中的 `PeriodSwipeLabSection`，验证默认值、切换方案与速度倍率及触觉开关立即更新 `UserDefaults.standard` 并反映给 `PeriodSwipeLabPreferences.currentConfig()`。
- **最小实现**：
  1. 新建 `ios/Contracts/Sources/KlineTrainerContracts/UI/PeriodSwipeLabSection.swift`：通过 `@AppStorage` 绑定三个 key，包含 5 套方案中文名称与特征说明、全局速度倍率分段器、触觉反馈开关，每行固定加 `.moveDisabled(true).deleteDisabled(true)`；
  2. 更新 `TrainingPeriodQuickSheet.swift` 与 `SettingsPeriodPaneView.swift` 嵌入 `PeriodSwipeLabSection()`；
  3. 同步更新 `.github/scripts/catalyst-uikit-baseline.txt`、`catalyst-total-baseline.txt`、`fixtures/pass-main-current.log`、`fixtures/all-passed.tests.json` 与 `catalyst-gate.test.sh`（严格按 `catalina`/`Mac Catalyst` 实测结果对齐 UIKit 数量与总测试数量，确保新增 `#if canImport(UIKit)` 测试名全局 ASCII 唯一）。

---

## 3. 全量验证清单（Verification Checklist）

1. `swift test --package-path ios/Contracts`（全绿，0 跳过）
2. `xcodebuild test -scheme KlineTrainerContracts-Package -destination 'platform=macOS,variant=Mac Catalyst' -only-testing:KlineTrainerContractsTests -resultBundlePath /tmp/d162-catalyst.xcresult | tee /tmp/d162-catalyst.log`（全绿，0 warning）
3. `bash .github/scripts/catalyst-gate.test.sh`（全绿）
4. `bash .github/scripts/catalyst-gate.sh /tmp/d162-catalyst.log`（全绿，确认无重复测试名、UIKit/total 与基线精确一致）
5. `xcodebuild build -project ios/KlineTrainer/KlineTrainer.xcodeproj -scheme KlineTrainer -destination 'generic/platform=iOS Simulator' CODE_SIGN_ALLOWED=NO`（编译全绿）
6. `git diff --stat` 检查零触碰 `backend/`、`CONTRACT_VERSION`、冻结契约文档；按 `engineering-quality` 检查改动面简洁性与无重复逻辑
7. 独立 L2 Pre-PR Review（`omp_review`）-> 记录 `FINAL_SHA` -> 推送开 PR -> GitHub Actions CI 全绿 -> 交付非程序员中文真机验收清单 & 5 套动效对比打分表
