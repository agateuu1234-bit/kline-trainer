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
   - `ios/Contracts/Sources/KlineTrainerContracts/Render/ChartContainerView.swift`（`onDrawingTouchPoint` 扩展为 `((PanelId, CGPoint, CGFloat) -> Void)?`；`notifyDrawingTouchIfUnshielded` 传入 `panelId`）
   - `ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingView.swift`（**保持 `ChartPanelsContainer` 的 `upperPanel: () -> Upper` / `lowerPanel: () -> Lower` 闭包签名不变**，避免破坏 `DrawingLayoutInvariantTests.swift`；新增可选 `onHorizontalDualMetricsChanged: ((CGFloat?, CGFloat?) -> Void)? = nil` 回调回传实测 `upperPanelWidth` 与 `panelsAreaWidth`）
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
  2. `DrawingTapHitShieldTests.swift`（UIKit 宿主测试，唯一 ASCII 测试名 `d162LandscapeDualPaneAutoDodgeAndLoupeShieldConvergence`）：
     - 验证横屏左右双屏宿主中停靠侧切换与 `suppressStylePanelForLoupe` 翻转后，`engine.drawingSession.shield[PanelId.upper.rawValue]` 与 `shield[PanelId.lower.rawValue]`（即 `[0]` / `[1]`）按 fail-closed 正确收敛，旧半区不残留屏蔽，且显隐恢复后重新收敛。
- **最小实现**：
  1. `TrainingLayoutMetrics.swift`：在 `DrawingStylePanelLayout` 内实现 `containerTouchMetrics`、`resolvedLandscapeDockSide`、`shouldSuppressForLoupe`；
  2. `ChartContainerView.swift`：将 `onDrawingTouchPoint` 类型改为 `((PanelId, CGPoint, CGFloat) -> Void)?`，在 `notifyDrawingTouchIfUnshielded` 传入 `panelId`；
  3. `TrainingView.swift`：
     - 将 `handleSinglePaneDrawingTouch` 替换为 `handleLandscapeDrawingTouch(panel:at:panelWidth:)`，结合可选实测 `landscapeDualUpperPanelWidth` / `landscapePanelsContainerWidth` 调用 `resolvedLandscapeDockSide(...)` 更新 `landscapeStylePanelSide`；
     - 在 `ChartPanelsContainer` 保持 `upperPanel: () -> Upper` / `lowerPanel: () -> Lower` 闭包签名不变，追加带默认值 `= nil` 的 `onHorizontalDualMetricsChanged: ((CGFloat?, CGFloat?) -> Void)? = nil` 将实测容器宽及左屏宽传回 `TrainingView`；
     - 将 `suppressStylePanelForLoupe` 改为调用 `DrawingStylePanelLayout.shouldSuppressForLoupe(...)`；
     - 保持既有 `stylePanelWillBeVisible`、`syncPanelShields()`、`.opacity`/`.allowsHitTesting` 与 `.task(id: suppressStylePanelForLoupe)` 结构，严守 `DrawingStylePanelSourceGuardTests.swift` 全量字符串切片守卫。
- **验证命令**：
  - `swift test --package-path ios/Contracts --filter TrainingLayoutMetricsTests`
  - `xcodebuild test -scheme KlineTrainerContracts-Package -destination 'platform=macOS,variant=Mac Catalyst' -only-testing:KlineTrainerContractsTests/DrawingTapHitShieldTests`

---

### Slice 2：PeriodSwipeFeelConfig（5 方案 + 3 倍率 + UserDefaults）与布局扩展
- **先行失败测试**：
  1. `PeriodSwipeFeelConfigTests.swift`：
     - 验证 `PeriodSwipePreset` 包含全部 5 个枚举值（`.baseline`、`.wenhuaSteady`、`.dampedSpring`、`.interactiveDrag`、`.parallaxLayered`）及默认值 `.wenhuaSteady`；
     - 验证 `PeriodSwipeSpeedScale`（`1.0` / `1.35` / `1.7`）作用于非基准预设并严格豁免 `.baseline`（始终保持 `0.165s` / `0.145s..0.170s` / `0.24s` 静音）；
     - 验证 `PeriodSwipeFeelConfig.animationProfile(velocityY:)` 输出各预设的时长区间、曲线控制点、Scheme 3 弹簧角频率 `ω0 = 4.0 / (0.92 * targetDuration)`（1.0x `settlingDuration` ∈ `[0.35, 0.45]`）、Scheme 5 视差参数，及 `effectiveHapticsEnabled` 门控；
     - 验证隔离 `UserDefaults(suiteName:)` 下 `PeriodSwipeLabPreferences` 读写一致及坏值自动回退默认值；
     - 验证 `PeriodSwipeInteractivePhysics`：边界 `RubberBand.damp(over:dimension: max(containerHeight, 120) * 0.30)` 软上限（`< 0.30 * containerHeight` 且包含 `max(..., 120)` 下界）与“边界永不提交切换”、有目标 `>= 0.28 * height` 提交、反向甩回否定提交（`velocityAlongCandidate < -180`）、甩动快速提交（`>= 320 pt/s && distance >= 12`）。
  2. `PeriodSwipeTransitionLayoutTests.swift`：补充验证传入新 `animationProfile` 的 `makeStripSpec` / `makeBoundaryBounceSpec` / `makeHorizontalDual*` 工厂方法，同时保留原无参基准断言不变。
- **最小实现**：
  1. 新建 `PeriodSwipeFeelConfig.swift`：定义 `PeriodSwipePreset`、`PeriodSwipeSpeedScale`、`PeriodSwipeFeelConfig`、`PeriodSwipeLabPreferences`、`PeriodSwipeTimingMode`、`PeriodSwipeParallaxSpec`、`PeriodSwipeAnimationProfile`、`PeriodSwipeInteractivePhysics`；
  2. 更新 `PeriodSwipeTransitionLayout.swift`：保留所有既有常量与公开函数签名，新增默认 `.baseline` 的 `animationProfile` 属性与传参重载/默认值。
- **验证命令**：
  - `swift test --package-path ios/Contracts --filter PeriodSwipeFeelConfigTests`
  - `swift test --package-path ios/Contracts --filter PeriodSwipeTransitionLayoutTests`

---

### Slice 3：手势实时竖滑链路（Scheme 4）与只读目标周期预览渲染
- **先行失败测试**：
  1. `GestureClassifiersTests.swift`：
     - 验证 `enableInteractiveVerticalDrag == false`（默认）时 `.verticalRejected + .changed` 返回 `verticalDrag == nil`，与现网严格一致；
     - 验证 `enableInteractiveVerticalDrag == true` 时：`.verticalRejected` 阶段 `.changed` 发射 `.updated(translationY:velocityY:)`、`.ended` 发射 `.ended(translationY:velocityY:)`（且 `periodSwipe == nil`）、`.cancelled` 发射 `.cancelled`、多指 `singlePanSupersede` 打断 `.verticalRejected` 时发射 `.cancelled` 并归 `.idle`；
     - 验证单指横滑触发 `.horizontalActive` 时不发射 `verticalDrag`、零干扰画线与双指缩放。
  2. `TrainingEnginePeriodPaneTests.swift`：
     - 验证 `engine.previewPanelStatesAfterStep(_ direction:)` 在单屏及双屏下正确返回目标周期 `PanelViewState`，在边界返回 `nil`，且调用前后 `engine.upperPanel`、`engine.lowerPanel`、`tick`、`position`、`drawingSession` 完全未被修改；
     - 验证 `RenderStateBuilder.make(..., panelStateOverride:)` 使用覆写面板数据生成目标周期 `KLineRenderState` 而不污染原引擎面板数据。
  3. 验证 `DrawingGestureSourceGuardTests`（`handleSinglePan..handleTwoFingerPan` 不含 `drawingMode`）与 `PublicGestureSurfaceTests` 保持全绿；同时于 Catalyst 运行 `ChartGestureArbiter` 相关测试验证 `#if canImport(UIKit)` 编译与 `onVerticalDrag` 转发行为。
- **最小实现**：
  1. `GestureClassifiers.swift`：添加 `VerticalDragEmission`、`SinglePanStep.verticalDrag`（默认值 `nil`），更新 `singlePanStep` 和 `singlePanSupersede`（`enableInteractiveVerticalDrag: Bool = false`）；
  2. `ChartGestureArbiter.swift`：添加 `onVerticalDrag: ((VerticalDragEmission) -> Void)?` 与 `isInteractiveVerticalDragEnabled: (() -> Bool)?`，在 `handleSinglePan` 及 `supersedeSinglePanForMultitouch` 中按上述纯逻辑透传；
  3. `TrainingEngine.swift`：实现只读方法 `previewPanelStatesAfterStep(_ direction: PeriodDirection) -> (upper: PanelViewState, lower: PanelViewState)?`（复用 `SessionPeriodPlanner`）；
  4. `RenderStateBuilder.swift`：增加可选参数 `panelStateOverride: PanelViewState? = nil` 并在构建 `RenderState` 前安全选用覆写副本。
- **验证命令**：
  - `swift test --package-path ios/Contracts --filter GestureClassifiersTests`
  - `swift test --package-path ios/Contracts --filter TrainingEnginePeriodPaneTests`
  - `xcodebuild test -scheme KlineTrainerContracts-Package -destination 'platform=macOS,variant=Mac Catalyst' -only-testing:KlineTrainerContractsTests/DrawingGestureSourceGuardTests -only-testing:KlineTrainerContractsTests/PeriodSwipeTransitionUIKitTests`

---

### Slice 4：5 方案动画引擎、首帧快拍、无闪烁撤除、四排版与触觉反馈
- **先行失败测试（`PeriodSwipeTransitionUIKitTests.swift`，全唯一 ASCII 测试名）**：
  - `d162PresetBaselinePreservesExactTimingAndCurve`：Scheme 1 通过 `performAnimatedSwitch(swipe:engine:velocityY:)` 执行，与现网基准 `0.165s` / `(0.25,0.46,0.45,0.94)` 完全一致；
  - `d162PresetWenhuaSteadyAndSpeedMultipliers`：Scheme 2 `1.0x` 时长在 `[0.28, 0.32]`，`1.35x` / `1.7x` 比例准确、Scheme 1 不受倍率缩放；
  - `d162PresetDampedSpringUsesCASpringAnimation`：Scheme 3 挂载真实 `CASpringAnimation`（同时仍满足 `as? CABasicAnimation`）且 1.0x `settlingDuration` 在 `[0.35, 0.45]`；
  - `d162PresetParallaxLayeredBuildsDimScrimAndEdge`：Scheme 5 创建独立 outgoing + dim scrim (`alpha` 动画至 `0.22`) 与 incoming 边线层；
  - `d162InteractiveDragLiveOffsetReversalBoundaryRubberBandAndCancel`：Scheme 4 经 `updateInteractiveDrag` / `endInteractiveDrag` / `cancelInteractiveDrag` 验证 `.changed` 实时更新层位移（**零 `@Observable` 失效回调**）、中途反转方向、边界软橡皮筋不提交、达到阈值 `.ended` 提交切换、多指取消归位撤层；
  - `d162AllFourLayoutsAndRapidInterruptSafety`：覆盖竖屏单屏、竖屏上下双屏、横屏单屏、横屏左右双屏四种排版及连续两次快速 `performAnimatedSwitch(swipe:engine:velocityY:)` 旧 `generation` token 防误删恢复；
  - `d162HapticsGatingRespectsBaselineAndToggle`：通过可测 `PeriodSwipeHapticsSink` 验证触觉正向触发（`.wenhuaSteady`/`.dampedSpring`/`.interactiveDrag`/`.parallaxLayered` 且 `hapticsEnabled == true` 在提交切换与首次边界回弹触发卡点）以及静音门控（`.baseline` 永远静音、`hapticsEnabled == false` 全方案静音）。
- **最小实现**：
  1. `KLineView.swift`：添加 `public private(set) var hasPendingDisplay: Bool = false`，在 `setNeedsDisplay()`/`setNeedsDisplay(_:)` 置 `true`，`draw(_:)` 完成后置 `false`；
  2. `ChartContainerView.swift`：
     - `rasterizeKLineView` 设 `format.preferredRange = .standard`，无挂起重绘优先走 `layer.render(in:)`，存在待刷更新时回落 `drawHierarchy(in: bounds, afterScreenUpdates: true)`；
     - 在 `syncPeriodSwipeProvider()` 一并注册 `registerPreviewSnapshotProvider`（使用可复用离屏 `KLineView` + `RenderStateBuilder.make(..., panelStateOverride:)` 只读出图）；
     - 接线 `arbiter.onVerticalDrag` 到 `ChartContainerView.onVerticalDrag`；
  3. `PeriodSwipeTransitionController.swift`：
     - 保持零参初始化与全 `@ObservationIgnored` 内部状态；
     - 显式实现 `PeriodSwipeHapticsEngine`（含可选可测 `sink` 计数/录制接口，受 `effectiveHapticsEnabled` 门控）、`registerPreviewSnapshotProvider` 及按手势清理的两方向截图缓存；
     - 显式实现 `updateInteractiveDrag(...)`、`endInteractiveDrag(...)`、`cancelInteractiveDrag()` 与 `feelConfigProvider` 注入点（默认 `PeriodSwipeLabPreferences.currentConfig`）；
     - 在 `PeriodConveyorHostView` 实现 `CASpringAnimation` 提交（`ω0 = 4.0 / (0.92 * targetDuration)`）、Scheme 5 视差容器、Scheme 4 实时跟手容器构建及无隐式动画位移/惯性收尾、以及 `CATransaction.setDisableActions(true)` 原子撤除叠层；
     - 连续快切打断时若 `activeStrip` 存在则优先以 `activeStrip` 当前视觉快照承接过渡，并递增 `generation` 保护新动画；
  4. `TrainingView.swift`：将 `ChartPanelsContainer` / `ChartContainerView` 的 `onVerticalDrag` 接入 `periodSwipeController`（按当前 `engine.paneMode`、`layoutConfig.dualPaneAxis`、`engine.sessionPeriodOrder`、`SessionPeriodPlanner.availableOrder(from: engine.sessionPeriodOrder, allCandles: engine.allCandles)` 与 `periodDirection(for:)` 计算方向与边界，全程零 `@State` 写入）。
- **验证命令**：
  - `xcodebuild test -scheme KlineTrainerContracts-Package -destination 'platform=macOS,variant=Mac Catalyst' -only-testing:KlineTrainerContractsTests/PeriodSwipeTransitionUIKitTests`

---

### Slice 5：「切周期动效实验室」UI 双入口（`PeriodSwipeLabSection`）与 Gate 同步
- **先行失败测试（`PeriodSwipeTransitionUIKitTests.swift`）**：
  - `d162LabSectionRendersAndUpdatesUserDefaultsImmediately`：通过 `UIHostingController` 承载 `TrainingPeriodQuickSheet` / `SettingsPeriodPaneView` 中的 `PeriodSwipeLabSection`，验证默认值、切换方案与速度倍率及触觉开关立即更新 `UserDefaults.standard` 并反映给 `PeriodSwipeLabPreferences.currentConfig()`。
- **最小实现**：
  1. 新建 `ios/Contracts/Sources/KlineTrainerContracts/UI/PeriodSwipeLabSection.swift`：通过 `@AppStorage` 绑定三个 key，包含 5 套方案中文名称与特征说明、全局速度倍率分段器、触觉反馈开关，每行固定加 `.moveDisabled(true).deleteDisabled(true)`；
  2. 更新 `TrainingPeriodQuickSheet.swift` 与 `SettingsPeriodPaneView.swift` 嵌入 `PeriodSwipeLabSection()`；
  3. 同步更新 `.github/scripts/catalyst-uikit-baseline.txt`、`catalyst-total-baseline.txt`、`fixtures/pass-main-current.log`、`fixtures/all-passed.tests.json` 与 `catalyst-gate.test.sh`（严格按 `Mac Catalyst` 实测结果对齐 UIKit 数量与总测试数量，确保新增 `#if canImport(UIKit)` 测试名全局 ASCII 唯一）。
- **验证命令**：
  - `xcodebuild test -scheme KlineTrainerContracts-Package -destination 'platform=macOS,variant=Mac Catalyst' -only-testing:KlineTrainerContractsTests/PeriodSwipeTransitionUIKitTests`
  - `bash .github/scripts/catalyst-gate.test.sh`

---

## 3. 全量验证清单（Verification Checklist）

1. `swift test --package-path ios/Contracts`（全绿，0 跳过）
2. `xcodebuild test -scheme KlineTrainerContracts-Package -destination 'platform=macOS,variant=Mac Catalyst' -only-testing:KlineTrainerContractsTests -resultBundlePath /tmp/catalyst.xcresult | tee /tmp/catalyst.log`（全绿；`Sources/` 0 编译 warning 满足 G4 门禁，匹配 `catalyst-result-tests.sh` 默认 `/tmp/catalyst.xcresult` 契约）
3. `bash .github/scripts/catalyst-gate.test.sh`（全绿）
4. `bash .github/scripts/catalyst-gate.sh /tmp/catalyst.log`（全绿，确认无重复测试名、UIKit/total 与基线精确一致，0 `Sources/` warning）
5. `xcodebuild build -project ios/KlineTrainer/KlineTrainer.xcodeproj -scheme KlineTrainer -destination 'generic/platform=iOS Simulator' CODE_SIGN_ALLOWED=NO`（编译全绿）
6. `rm -f /tmp/catalyst.log && rm -rf /tmp/catalyst.xcresult` 清理临时产物；`git diff --stat` 检查零触碰 `backend/`、`CONTRACT_VERSION`、冻结契约文档；按 `engineering-quality` 检查改动面简洁性与无重复逻辑
7. 独立 L2 Pre-PR Review（`omp_review`）-> 记录 `FINAL_SHA` -> 推送开 PR -> GitHub Actions CI 全绿 -> 交付非程序员中文真机验收清单 & 5 套动效对比打分表

---

## 4. 独立计划评审记录（Independent Review Record — Plan）

- **Stage / Tier**: Plan / L2
- **Reviewer**: `go_glm53` (requested & observed: `opencode-go` / `glm-5.3`, effort `high`, `omp_review` `repository_read_only`)
- **Round 1 Verdict**: `FAIL`（3 MAJOR、5 MINOR、5 NOTE：定位 `/tmp/catalyst.xcresult` 路径契约、`ChartPanelsContainer` 闭包兼容性防止 `DrawingLayoutInvariantTests` 编译破坏、各切片 Catalyst 验证命令完整性及若干精确符号名）
- **Round 2 Verdict**: `PASS`（0 BLOCKER、0 MAJOR、0 MINOR；确认所有切片、路径契约、符号名称与源码守卫兼容性已完整就绪；实现阶段保留 `max(targetDuration, 0.12)` 除数保护下界）
