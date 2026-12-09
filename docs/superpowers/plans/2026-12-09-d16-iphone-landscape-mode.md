# D1.6 Implementation Plan — iPhone 训练页横屏模式（全屏单屏 & 左右双屏看盘）

**Date**: 2026-12-09  
**Spec**: `docs/superpowers/specs/2026-12-09-d16-iphone-landscape-mode-design.md` (L2 Spec Review R2: PASS)  
**Baseline**: `origin/main` (`0ce55d1d`)  
**Branch**: `feat/d16-iphone-landscape-mode`

---

## Global Constraints & Guardrails
- No backend edits, no `CONTRACT_VERSION` edits, no edits to frozen contracts (`docs/governance/m01-*`, `m04-*`, `m05-*`), no untracked mockup commits, no commits to `main`, no iPad screens.
- Preserve every existing source-guard anchor in `TrainingViewShellSourceGuardTests.swift`, `DrawingTapHitShieldTests.swift`, `DrawingStylePanelSourceGuardTests.swift`, and `DrawingLoupeSinglePaneTests.swift`.
- Zero warnings in `ios/Contracts/Sources/` (enforced by `.github/scripts/catalyst-gate.sh`).
- All orientation UIKit APIs (`UIApplicationDelegateAdaptor`, `UIInterfaceOrientationMask`, `UIWindowScene.GeometryPreferences.iOS`, `setNeedsUpdateOfSupportedInterfaceOrientations`) strictly gated under `#if canImport(UIKit) && !targetEnvironment(macCatalyst)`.
- All `#if canImport(UIKit)` test blocks in `KlineTrainerContractsTests` must use plain `#if canImport(UIKit)` with `@Test("...")` or parameterless `@Test func ...()` so `.github/scripts/uikit-expected-tests.py` classifies them cleanly.

---

## Task 1: Pure Orientation Policy, State Machine & Controller (`AppOrientationController.swift`)
- **TDD First**: Create `ios/Contracts/Tests/KlineTrainerContractsTests/App/AppOrientationPolicyTests.swift`:
  - Test `AppOrientationPolicy.scope(isTrainingActive:isAnalyticsPresented:hasActiveModal:)` across all 8 combinations (only `(true, false, false)` yields `.trainingAllowLandscape`; settlement over active training yields `.portraitOnly`).
  - Test `AppOrientationState` initial state (`.portraitOnly`, `.automatic`, supported = `.portrait`).
  - Test calling `setScope(.portraitOnly)` when already `.portraitOnly` returns `nil` and keeps `.portrait`.
  - Test entering `.trainingAllowLandscape`: supported = `.allButUpsideDown`, `setScope` returns `nil` (allows auto-rotate when system lock is off).
  - Test `requestManualToggle(isCurrentlyLandscape: false)` in training → `.forcedLandscape`, `supportedOrientations == .landscape`, returns `.landscapeRight`.
  - Test `requestManualToggle(isCurrentlyLandscape: true)` in training → `.forcedPortrait`, `supportedOrientations == .portrait`, returns `.portrait`.
  - Test `requestManualToggle` in `.portraitOnly` → no-op returning `nil`, state unchanged.
  - Test exiting training (`.trainingAllowLandscape` → `.portraitOnly`) resets `manualPreference = .automatic`, sets `supportedOrientations == .portrait`, and returns `.portrait` (even if user had tapped `↻ 横屏` or was in auto-landscape).
- **Implementation**: Create `ios/Contracts/Sources/KlineTrainerContracts/App/AppOrientationController.swift`:
  - Pure types outside `#if canImport(UIKit)`: `OrientationMaskOptions`, `AppOrientationScope`, `AppOrientationLockPreference`, `AppOrientationPolicy`, `AppOrientationState`.
  - `@MainActor @Observable public final class AppOrientationController` with `public static let shared`, `apply(scope:)`, `toggleManualOrientation(isCurrentlyLandscape:)`, and:
    - Under `#if canImport(UIKit) && !targetEnvironment(macCatalyst)`: `supportedInterfaceOrientations: UIInterfaceOrientationMask` (mapping `OrientationMaskOptions` to `UIInterfaceOrientationMask`) + `syncSystemOrientation(requestedGeometry:)`.
    - Under `#else` (macOS host & Mac Catalyst): `private func syncSystemOrientation(requestedGeometry: OrientationMaskOptions?) {}` no-op stub so ungated `apply(scope:)` / `toggleManualOrientation` compile cleanly on both macOS SwiftPM and Mac Catalyst.
- **Verification**: `swift test --package-path ios/Contracts --filter AppOrientationPolicyTests`.

---

## Task 2: Layout Metrics, D2-Reusable Axis & Compact Period Bar (`TrainingLayoutMetrics.swift`, `SinglePanePeriodBar.swift`)
- **TDD First**: Create `ios/Contracts/Tests/KlineTrainerContractsTests/UI/TrainingLayoutMetricsTests.swift`:
  - Test `TrainingLayoutConfiguration.resolve(containerSize:isRegularWidthAndHeight:)` for:
    - iPhone 16 Portrait (`393×852`, `false`) → `.portrait`, `.vertical`, `isCompactLandscape == false`, `singlePanePeriodBarHeight == 30`, `topBarHeight == nil`, `showsManualRotationButton == true`.
    - iPhone 16 Landscape (`852×393`, `false`) → `.landscape`, `.horizontal`, `isCompactLandscape == true`, `topBarHeight == 35`, `singlePanePeriodBarHeight == 25`, `bottomBarHeight == 43`, `showsManualRotationButton == true`.
    - iPhone SE Landscape (`667×375`, `false`) → `.landscape`, `.horizontal`, `isCompactLandscape == true`.
    - iPhone Pro Max Landscape (`932×430`, `false` because vertical size class is compact!) → `.landscape`, `.horizontal`, `isCompactLandscape == true`.
    - Zero/degenerate `containerSize` (`0×0`) → safe portrait fallback.
    - Large Tablet/Desktop (`1024×768`, `true`) → `.largeTabletOrDesktop`, `dualPaneAxis == .vertical`, `isCompactLandscape == false`, `showsManualRotationButton == false`, `maxVisibleSubCharts == 4`.
  - Test `maxVisibleSubCharts(paneMode:)` on compact landscape (`.dual` → `2`, `.single(.upper)` → `2`, `.single(.lower)` → `2`) vs compact portrait (`.dual` → `2`, `.single(.upper)` → `4`).
  - Under `#if canImport(UIKit)`: test `TrainingLayoutConfiguration.sharedBottomBarHeight == BottomBarMetrics.height`.
- **Implementation**:
  - Create `ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingLayoutMetrics.swift` (with literal `sharedBottomBarHeight: CGFloat = 43`, no UIKit import).
  - Update `ios/Contracts/Sources/KlineTrainerContracts/UI/SinglePanePeriodBar.swift`: preserve `SinglePanePeriodBarMetrics.height == 30`, add `compactLandscapeHeight: CGFloat = 25` and `height(for:)`, and add `var barHeight: CGFloat = SinglePanePeriodBarMetrics.height` to `SinglePanePeriodBar`.
- **Verification**: `swift test --package-path ios/Contracts --filter TrainingLayoutMetricsTests`.

---

## Task 3: Landscape Loupe Geometry & Host Plumbing (`DrawingLoupeGeometry.swift`, `DrawingLoupeGeometry+SinglePane.swift`, `DrawingLoupeView.swift`)
- **TDD First**:
  - Extend `DrawingLoupeGeometryTests.swift` with horizontal dual-pane tests:
    - Left drag (`.upper`) → loupe frame inside right pane (`lowerFrame`), vertically centered, `minX == lowerFrame.minX + 6`, `width == lowerFrame.width - 12`, `height <= lowerFrame.height - topInset - bottomInset`, disjoint from `upperFrame`.
    - Right drag (`.lower`) → loupe frame inside left pane (`upperFrame`), disjoint from `lowerFrame`.
    - Fail-closed `.zero` on degenerate widths/heights or NaN/Inf.
  - Extend `DrawingLoupeSinglePaneTests.swift` with landscape single-pane tests (`734×285` and `549×270` safe areas):
    - Capped width (`<= 300pt`), opposite corner placement with `20pt` deadband hysteresis, `frame` strictly inside `panelFrame` and below `topSafeInset`, zero overlap with finger point even inside deadband.
- **Implementation**:
  - Update `DrawingLoupeLayout.loupeFrame(sourcePanel:upperFrame:lowerFrame:dualAxis:)` (`dualAxis: DualPaneLayoutAxis = .vertical` default preserves existing callers).
  - Update `DrawingLoupeLayout.singlePaneLoupeFrame` for `panelFrame.width > panelFrame.height` (`loupeWidth = min(max(150, floor(panelFrame.width * 0.40)), min(300, maxWidth))`).
  - Update `DrawingLoupeHostView` and `DrawingLoupeHostView.Coordinator` in `DrawingLoupeView.swift` to accept `dualAxis: DualPaneLayoutAxis = .vertical` and forward to `DrawingLoupeLayout.loupeFrame(..., dualAxis:)`.
- **Verification**: `swift test --package-path ios/Contracts --filter "DrawingLoupe"`.

---

## Task 4: Landscape Edge-Tap Policy & Horizontal Dual-Pane Period Conveyor (`DrawingEdgeTapPolicy.swift`, `PeriodSwipeTransitionLayout.swift`, `PeriodSwipeTransitionController.swift`)
- **TDD First**:
  - Update `DrawingEdgeTapPolicyTests.swift`:
    - `forwardedLowerPanelTopPoint(..., dualAxis: .horizontal)` returns `nil` even inside bottom `topEdgeSlop`.
    - Replace `forwardedUpperPanelTopPoint` tests with `forwardedTopBarTapTarget(fromTopBarLocation:barWidth:dualAxis:dividerThickness:)`: routes `.vertical` to `.upper`, routes `.horizontal` left half to `.upper`, right half (subtracting `panelWidth + dividerThickness`) to `.lower`, and returns `nil` on the divider hairline or out-of-bounds/non-finite inputs.
  - Extend `PeriodSwipeTransitionLayoutTests.swift` & `PeriodSwipeTransitionUIKitTests.swift`:
    - Test `makeHorizontalDualStripSpec` (`.up` / `.down`, exact column `CGRect` slots, vertical divider frame, `slideDeltaY == ±panelHeight`, `reduceMotion == true` returns `nil`) and `makeHorizontalDualBounceSpec` (`.currentUpper` / `.currentLower`, vertical divider, `bounceDeltaY`).
    - UIKit test (verified in Task 7 Catalyst run) asserting `PeriodSwipeTransitionController` with `dualPaneAxis = .horizontal` switches paired periods on `.up` / `.down`, triggers boundary bounce at boundary with `activeHorizontalBoundaryBounceSpec != nil`, and cleans up cleanly on `cancelTransition()`.
- **Implementation**:
  - Update `DrawingEdgeTapPolicy.swift`: add `dualAxis: DualPaneLayoutAxis = .vertical` to `forwardedLowerPanelTopPoint`; replace `forwardedUpperPanelTopPoint` cleanly with `forwardedTopBarTapTarget(fromTopBarLocation:barWidth:dualAxis:dividerThickness:)` (no dead code left behind).
  - Update `PeriodSwipeTransitionLayout.swift` with `PeriodConveyorColumnSlotFrame`, `PeriodConveyorHorizontalDualStripSpec`, `PeriodConveyorHorizontalDualBounceSpec`, `makeHorizontalDualStripSpec`, and `makeHorizontalDualBounceSpec`.
  - Update `PeriodSwipeTransitionController.swift` (`dualPaneAxis`, horizontal snapshot capture for both panels, `PeriodConveyorHostView.buildHorizontalSlotContainer`, `playHorizontalDual`, `playHorizontalDualBoundaryBounce`).
- **Verification**: `swift test --package-path ios/Contracts --filter "DrawingEdgeTapPolicyTests|PeriodSwipeTransitionLayoutTests"` (UIKit test in `PeriodSwipeTransitionUIKitTests.swift` runs in Task 7 Catalyst pass).

---

## Task 5: Xcode Project, AppDelegate, AppRootView & ChartContainerView Wiring
- **Implementation**:
  - `ios/KlineTrainer/KlineTrainer.xcodeproj/project.pbxproj`: set `INFOPLIST_KEY_UISupportedInterfaceOrientations_iPhone = "UIInterfaceOrientationPortrait UIInterfaceOrientationLandscapeLeft UIInterfaceOrientationLandscapeRight"` in both Debug (`CFF11FA9...`) & Release (`CFF11FAA...`); keep iPad portrait-only.
  - `ios/KlineTrainer/KlineTrainer/KlineTrainerApp.swift`: under `#if canImport(UIKit) && !targetEnvironment(macCatalyst)`, define `KlineTrainerAppDelegate: NSObject, UIApplicationDelegate` implementing `application(_:supportedInterfaceOrientationsFor:)` returning `AppOrientationController.shared.supportedInterfaceOrientations` (mapping `OrientationMaskOptions` to `UIInterfaceOrientationMask`), and attach `@UIApplicationDelegateAdaptor(KlineTrainerAppDelegate.self) private var appDelegate`.
  - `ios/Contracts/Sources/KlineTrainerContracts/App/AppRootView.swift`: add `desiredOrientationScope` computed via `AppOrientationPolicy.scope(isTrainingActive: router.activeTraining != nil, isAnalyticsPresented: router.isAnalyticsPresented, hasActiveModal: router.activeModal != nil)`, applying `AppOrientationController.shared.apply(scope: desiredOrientationScope)` in `.onAppear` and `.onChange(of: desiredOrientationScope)` (observed across `activeTraining != nil`, `isAnalyticsPresented`, and `activeModal?.id`).
  - `ios/Contracts/Sources/KlineTrainerContracts/Render/ChartContainerView.swift`: add `dualPaneAxis: DualPaneLayoutAxis = .vertical` (preserving public 2/3-arg `init`), resolve `referenceSize = (view.window?.bounds.size).flatMap { ($0.width > 0 && $0.height > 0) ? $0 : nil } ?? bounds.size` in `currentMaxVisibleSubCharts`, and pass `dualAxis: dualPaneAxis` to `DrawingEdgeTapPolicy.forwardedLowerPanelTopPoint`.
- **Verification**:
  - Create `ios/Contracts/Tests/KlineTrainerContractsTests/App/LandscapeOrientationWiringSourceGuardTests.swift` (host-runnable) asserting:
    1. `AppRootView.swift` computes `desiredOrientationScope` with `AppOrientationPolicy.scope(` using `router.activeTraining != nil`, `router.isAnalyticsPresented`, `router.activeModal != nil`, and calls `AppOrientationController.shared.apply(scope: desiredOrientationScope)` in `.onAppear` and `.onChange(of: desiredOrientationScope)`.
    2. `ChartContainerView.swift` resolves `view.window?.bounds.size` in `currentMaxVisibleSubCharts` and passes `dualAxis: dualPaneAxis` to `DrawingEdgeTapPolicy.forwardedLowerPanelTopPoint`.
    3. `SubChartCapacityPolicy.maxVisibleSubCharts` resolves `2` for landscape window bounds (`852×393`) even when an individual pane size (`274×297`) is taller than wide (note: live `UIWindow` runtime path is verified on real device in acceptance checklist because headless Catalyst tests have no `UIWindow`).

---

## Task 6: TrainingView, ChartPanelsContainer, Top Bar, Bottom Bars, TradeBox, Drawing Overlays & Quick Sheets
- **Implementation**:
  - `ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingView.swift`:
    - Geometry + size class tracking (`viewportSize`, `horizontalSizeClass`, `verticalSizeClass`) → `TrainingLayoutConfiguration`.
    - `.onChange(of: layoutConfig.isCompactLandscape)`: cancel `periodSwipeController`, close `drawingSettingsPresented = false`, call `syncPanelShields()`.
    - Portrait top bar + `↻ 横屏` button (`accessibilityIdentifier("trainingOrientationToggleButton")`); compact 35pt single-row landscape top bar (`返回` + `stockNameDisplay` + `↩ 竖屏` | 5 metrics | `⏱` `📈` `✏️` `结束` / `退出`).
    - `topBarDrawingEdgeOverlay` (kept immediately before `private static let metricRowH`) routing via `DrawingEdgeTapPolicy.forwardedTopBarTapTarget`.
    - `ChartPanelsContainer`: `dualPaneAxis == .horizontal` uses `HStack(spacing: 0)` with `upperPanel()`, 1pt vertical separator, `lowerPanel()`, `.onGeometryChange(for: CGRect.self)` on both panels, `.task(id: dualPaneAxis)`, `dualAxis` passed to `ChartContainerView` & `DrawingLoupeHostView`, `barHeight` passed to `SinglePanePeriodBar`, `isCompactLandscape` passed to `DrawingStylePanel`, `periodSwipeController?.dualPaneAxis = dualPaneAxis`.
    - Pass `isCompactLandscape` to `TradeBoxView` & `DrawingSettingsPopover`.
  - `ios/Contracts/Sources/KlineTrainerContracts/UI/TradeActionBar.swift`, `DrawingModeBar.swift`, `ReviewControlBar.swift`: keep `.frame(height: BottomBarMetrics.height)`, extend `.background(.bar, ignoresSafeAreaEdges: [.bottom, .horizontal])`.
  - `ios/Contracts/Sources/KlineTrainerContracts/UI/TradeBoxView.swift`: add `isCompactLandscape: Bool = false` compact 3-row layout preserving `normalize` & `TradeConfirmGuard`.
  - `ios/Contracts/Sources/KlineTrainerContracts/UI/DrawingStylePanel.swift`, `DrawingTypeOverlay.swift`, `DrawingStyleParams.swift`, `DrawingTextStyleParams.swift`, `DrawingSettingsPopover.swift`: add `isCompactLandscape: Bool = false` compact landscape layouts while keeping all `DrawingStylePanelSourceGuardTests` invariants intact.
  - `ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingPeriodQuickSheet.swift`, `TrainingIndicatorQuickSheet.swift`: `.presentationDetents(verticalSizeClass == .compact ? [.large] : [.medium, .large])`.
- **Hosted Catalyst Tests**:
  - Extend `DrawingLayoutInvariantTests.swift` with horizontal dual-pane (`dualPaneAxis == .horizontal`) `ChartPanelsContainer` layout invariant test (frame equality across trading / drawing collapsed / drawing expanded top & bottom, and compact single-pane landscape).
  - Extend `DrawingBottomBarHeightTests.swift` with:
    - Landscape `734pt` width equal-height check across all 4 bottom bars (`<= 0.5pt` tolerance).
    - Compact landscape top bar width-fit test at `667×375` and `852×393` (`<= 667pt` / `<= 852pt` width, height `== 35pt`).
    - Compact landscape `TradeBoxView` fit test at `667×375` width & bounded height.

---

## Task 7: Catalyst Baselines, Full Verification, Quality Check, Pre-PR Review & PR Delivery
1. Regenerate Catalyst baselines if new UIKit tests or >30 total tests were added:
   - `python3 .github/scripts/uikit-expected-tests.py > .github/scripts/catalyst-uikit-baseline.txt`
   - Run Mac Catalyst tests (with `tee /tmp/catalyst-build.log` and `-resultBundlePath /tmp/catalyst.xcresult`), inspect actual swift-testing `Test run with N tests` count, update `.github/scripts/catalyst-total-baseline.txt` if needed (and document in PR description), then run:
     - `bash .github/scripts/catalyst-gate.test.sh`
     - `bash .github/scripts/catalyst-gate.sh /tmp/catalyst-build.log`
2. Host tests: `swift test --package-path ios/Contracts` (0 failures).
3. iOS Simulator app build:
   ```bash
   xcodebuild build \
     -project ios/KlineTrainer/KlineTrainer.xcodeproj \
     -scheme KlineTrainer \
     -destination 'generic/platform=iOS Simulator' \
     -derivedDataPath /tmp/app-derived \
     CODE_SIGNING_ALLOWED=NO 2>&1 | tee /tmp/app-build.log
   ```
   Verify `** BUILD SUCCEEDED **` and zero `error:` lines.
4. Incremental Swift quality check (`./scripts/quality-check.sh --incremental --swift --base origin/main --head HEAD --enforce-mode observe` or manual complexity/cohesion audit if SwiftLint/Lizard absent locally).
5. L2 Pre-PR Review on full branch diff (`git diff origin/main...HEAD`) until **PASS**, record review blocks + `FINAL_SHA`.
6. Push `feat/d16-iphone-landscape-mode`, open PR, confirm all 4 GitHub CI checks pass, deliver PR + non-programmer Chinese real-device acceptance checklist (explicitly covering exit snap-back to portrait and iOS Portrait Lock toggle).
