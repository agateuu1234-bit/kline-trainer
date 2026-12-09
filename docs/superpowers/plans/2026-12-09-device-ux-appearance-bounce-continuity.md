# Device UX Fixes & Optimizations (Appearance Sync, Period Boundary Bounce, Dual-Pane Viewport Continuity) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans (inline execution) or superpowers:subagent-driven-development to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Fix `夜间模式 → 跟随系统` sheet/navigation appearance desync, add damped boundary bounce feedback at min/max period boundaries, and preserve the surviving panel's viewport (`visibleCount`, `offset`, `interactionMode`) with historical linkage during dual-pane vertical period swipes.

**Architecture:**
1. Replace SwiftUI `.preferredColorScheme(_:)` in `AppRootView` with a UIKit `WindowAppearanceBridge` (`UIViewRepresentable` + `WindowAppearanceApplier`) that sets `UIWindow.overrideUserInterfaceStyle` across scene windows and clears stale `overrideUserInterfaceStyle` overrides down the presented view controller chain.
2. Extend `PeriodSwipeTransitionLayout` and `PeriodSwipeTransitionController` with a pure `PeriodBoundaryBounceSpec` and CoreAnimation keyframe bounce (`periodBoundaryBounce`) backed by an opaque theme-matched backdrop inside `PeriodConveyorHostView` so the 24–34pt overscroll gutter never causes chart ghosting, while honoring Reduce Motion and D31 boundary no-op invariants.
3. Migrate `TrainingEngine`'s zoom preference from slot-scoped `(upper, lower)` to period-scoped `[Period: Int]`, and migrate the surviving panel's clamped `visibleCount`, `offset`, and `interactionMode` (with `PanLinkage` alignment on the entering panel when scrolled in history) inside `switchPeriodCombo(direction:)` while preserving `DrawingGestureSourceGuardTests` source-slice invariants.

**Tech Stack:** Swift 6.0, SwiftUI, UIKit, QuartzCore (`CABasicAnimation` / `CAKeyframeAnimation`), Swift Testing, Mac Catalyst (`xcodebuild test`), iOS Simulator (`xcodebuild build`), `scripts/quality-check.sh`.

**Source of Truth:** Confirmed user requirements & approved design decisions (Option 2A discrete boundary bounce + Option 3A dual-pane historical linkage on entering panel), based on `origin/main` (`521abad9`, PR #276).

## Global Constraints

- Develop on dedicated branch `fix/device-ux-appearance-bounce-continuity` branched from `origin/main` (`521abad9`); deliver via PR.
- Production code in `ios/Contracts/Sources/` MUST have 0 compiler warnings (`catalyst-gate.sh` G4).
- **Per-period zoom policy:** `preferredVisibleCountByPeriod: [Period: Int]` stores zoom density per `Period` when pinched (`handlePinchChanged` / `applyFocusPreservingPinch`), and `preferredVisibleCount(for period: Period)` falls back to `RenderStateBuilder.defaultVisibleCount` (`80`) for any unpinched/unvisited period. `commitPeriodPairChange`, `applyReconciledPeriodPaneState`, and `resetPanelForDualReturn` keep reset semantics (their comment at `TrainingEngine.swift:574` is updated accordingly).
- **Backward compatibility:** Retain `displayModePrefersDark(_:)` in `Theme.swift` as a pure cross-platform public helper (covered by `ThemePaletteTests`), while `AppRootView` delegates live UIKit window styling to `WindowAppearanceBridge` + `uiUserInterfaceStyle(for:)`.
- Respect `DrawingGestureSourceGuardTests`: in `TrainingEngine.switchPeriodCombo(direction:)`, `next.upper != upperPanel.period` check MUST precede `.periodComboSwitched`, and `restoreDrawingSessionAfterPeriodChange()` MUST remain at the end of the function.
- Respect `TrackDUIViewSourceGuardTests` and `TrackDAnalyticsSourceGuardTests` on `AppRootView.swift` (`NavigationStack(path:)`, `.navigationBarBackButtonHidden(true)`, `.sheet(item:onDismiss:)`, no `.popover(`).
- Respect `PeriodSwipeTransitionController` zero `@Observable` invalidation invariant (`activeBoundaryBounceSpec` MUST be `@ObservationIgnored`).
- Respect system Reduce Motion (`isReduceMotionEnabled()`) for both period switch transitions and boundary bounce.
- All UIKit-gated tests MUST be registered in `.github/scripts/catalyst-uikit-baseline.txt`, and Catalyst baseline/fixtures updated if test counts change, so `catalyst-gate.sh` and `catalyst-gate.test.sh` pass.

## Review Focus

1. **Presented VC stale override on `.dark → .system`:** When a `.sheet` (`SettingsPanel`) was presented while `.dark` was active, SwiftUI/UIKit can leave `.dark` on the presented `UIHostingController` even after `UIWindow.overrideUserInterfaceStyle` returns to `.unspecified`; `WindowAppearanceApplier` must walk `presentedViewController` cycles safely and reset non-`.unspecified` overrides to `.unspecified`.
2. **Boundary bounce ghosting & D31 safety:** At min/max period boundaries, `PeriodConveyorHostView` sits over static `KLineView`s; bouncing without an opaque backdrop exposes underlying static candles, and any accidental `engine` mutation at boundary would discard pending drawing anchors (violating D31).
3. **Overscroll-in-progress dual period swipe:** Triggering `switchPeriodCombo` mid-horizontal-overscroll (bounce/deceleration active) must stop animators, clear `activeBounds`/`dragRaw`, and clamp the surviving panel's offset cleanly before and after migration so no overscroll gap leaks to the new slot.
4. **Target slot bounds difference & drawing mode invariant:** Migrating a surviving panel's `offset` between upper/lower slots with different frame sizes must re-clamp `offset` to target slot `offsetBounds`, and when `drawingSession.drawingModeActive == true`, `restoreDrawingSessionAfterPeriodChange()` must re-arm both panels with fresh `DrawingSnapshot`s reflecting the migrated `period / visibleCount / offset`.
5. **Rapid consecutive swipes / pan interruption:** Triggering a boundary bounce then panning, pinching, toggling pane mode, or swiping again must cancel via `generation` + `cancelTransition()` without stale completion blocks tearing down newer strips.

---

### Task 1: Appearance Sync (`夜间模式 → 跟随系统` Fix) [TDD]

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Theme/Theme.swift`
- Create: `ios/Contracts/Sources/KlineTrainerContracts/App/WindowAppearanceBridge.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/App/AppRootView.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/KLineView.swift` (update stale comments referencing `AppRootView.preferredColorScheme`)
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/ThemePaletteTests.swift`
- Create: `ios/Contracts/Tests/KlineTrainerContractsTests/App/WindowAppearanceSyncUIKitTests.swift`

**Interfaces:**
- Produces: `uiUserInterfaceStyle(for mode: DisplayMode) -> UIUserInterfaceStyle` and `WindowAppearanceApplier.apply(displayMode:to:)` in `Theme.swift`; `WindowAppearanceBridge` + `WindowAppearanceProbeView` in `WindowAppearanceBridge.swift`.
- Consumes: `DisplayMode`, `SettingsStore`, `KLineView.resolvedColorScheme`.

- [ ] **Step 1: Write failing UIKit + mapping tests**
  - Add `@Test` in `ThemePaletteTests.swift` (`#if canImport(UIKit)`) asserting `uiUserInterfaceStyle(for: .system) == .unspecified`, `.light -> .light`, `.dark -> .dark`.
  - Create `WindowAppearanceSyncUIKitTests.swift` (`#if canImport(UIKit)`) testing:
    - `WindowAppearanceApplier.apply(displayMode:to:)` + `WindowAppearanceProbeView` on a live `UIWindow` (`makeKeyAndVisible()`) with `rootViewController`, a presented VC pre-set to `overrideUserInterfaceStyle = .dark` (waiting on main runloop until `rootVC.presentedViewController === presentedVC` before asserting), and an embedded `KLineView`: transitions `.system -> .dark -> .system -> .light -> .system` verify window style, presented VC style reset to `.unspecified`, and `klineView.resolvedColorScheme`.
    - Source guard on `AppRootView.swift`: contains `WindowAppearanceBridge(displayMode:` and does NOT contain `.preferredColorScheme(`.
- [ ] **Step 2: Run Mac Catalyst UIKit tests to verify failure**
  - Run: `cd ios/Contracts && xcodebuild test -scheme KlineTrainerContracts-Package -destination 'platform=macOS,variant=Mac Catalyst' -only-testing:KlineTrainerContractsTests/UIChartPaletteTests -only-testing:KlineTrainerContractsTests/WindowAppearanceSyncUIKitTests -derivedDataPath /tmp/derived-t1`
  - Expected: FAIL to compile (`uiUserInterfaceStyle` / `WindowAppearanceApplier` / `WindowAppearanceProbeView` missing).
- [ ] **Step 3: Implement Theme mapping, WindowAppearanceBridge, AppRootView wiring, and KLineView comments**
  - Add `uiUserInterfaceStyle(for:)` and `WindowAppearanceApplier.apply(displayMode:to:)` in `Theme.swift` (`#if canImport(UIKit)`). Keep `displayModePrefersDark(_:)` untouched.
  - Create `WindowAppearanceBridge.swift` (`UIViewRepresentable` wrapping `WindowAppearanceProbeView`).
  - Update `AppRootView.swift`: remove `preferredColorScheme` computed property and both `.preferredColorScheme(...)` modifiers; attach `.background(WindowAppearanceBridge(displayMode: settings.settings.displayMode))` on `.sheet` content and root view.
  - Update stale comments in `KLineView.swift` (`:118`, `:140`, `:156`) to reference `WindowAppearanceBridge` / `UIWindow.overrideUserInterfaceStyle`.
- [ ] **Step 4: Run targeted Catalyst UIKit + Host tests**
  - Run: `cd ios/Contracts && xcodebuild test -scheme KlineTrainerContracts-Package -destination 'platform=macOS,variant=Mac Catalyst' -only-testing:KlineTrainerContractsTests/UIChartPaletteTests -only-testing:KlineTrainerContractsTests/WindowAppearanceSyncUIKitTests -derivedDataPath /tmp/derived-t1`
  - Run: `swift test --package-path ios/Contracts --filter DisplayModePrefersDarkTests`
  - Expected: PASS.
- [ ] **Step 5: Commit Task 1**
  - Commit `Theme.swift`, `WindowAppearanceBridge.swift`, `AppRootView.swift`, `KLineView.swift`, `ThemePaletteTests.swift`, `WindowAppearanceSyncUIKitTests.swift`.

---

### Task 2: Multi-Period Boundary Bounce (`多周期上下滑到达边界回弹`) [TDD]

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/ChartEngine/PeriodSwipeTransitionLayout.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/PeriodSwipeTransitionController.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/ChartEngine/PeriodSwipeTransitionLayoutTests.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/UI/PeriodSwipeTransitionUIKitTests.swift`

**Interfaces:**
- Produces: `PeriodConveyorSlotRole` cases `.currentUpper`, `.currentLower`, `.currentSingle`; `PeriodBoundaryBounceSpec`; `PeriodSwipeTransitionLayout.boundaryBounceDistance(velocityY:containerHeight:)` and `makeBoundaryBounceSpec(...)`; `PeriodConveyorHostView.playBoundaryBounce(...)`; `PeriodSwipeTransitionController.activeBoundaryBounceSpec`.
- Consumes: `PeriodSwipeTransitionController.canStep(direction:engine:)`, `UIChartPalette.forScheme(_:)`, `PeriodSwipeTransitionLayout`.

- [ ] **Step 1: Write failing layout & UIKit tests**
  - In `PeriodSwipeTransitionLayoutTests.swift`: add tests for `boundaryBounceDistance` bounds/velocity modulation/NaN/Inf/compact heights and `makeBoundaryBounceSpec` (dual `.up`/`.down`, single `.upper`/`.lower`, `reduceMotion: true` returning `nil`, invalid heights returning `nil`).
  - In `PeriodSwipeTransitionUIKitTests.swift`: update boundary step inside `performAnimatedSwitchDualConveyorAndTokens` and add a dedicated boundary bounce test covering dual top/bottom, single top/bottom, Reduce Motion suppression, D31 drawing-session preservation (pending anchors + selection untouched), opaque backdrop presence, `CAKeyframeAnimation(forKey: "periodBoundaryBounce")`, stale token isolation, `cancelTransition()`, and zero `@Observable` invalidations.
- [ ] **Step 2: Run layout & UIKit tests to verify failure**
  - Run: `swift test --package-path ios/Contracts --filter PeriodSwipeTransitionLayoutTests`
  - Run: `cd ios/Contracts && xcodebuild test -scheme KlineTrainerContracts-Package -destination 'platform=macOS,variant=Mac Catalyst' -only-testing:KlineTrainerContractsTests/PeriodSwipeTransitionUIKitTests -derivedDataPath /tmp/derived-t2`
  - Expected: FAIL (missing `PeriodBoundaryBounceSpec` / `makeBoundaryBounceSpec` / `activeBoundaryBounceSpec`).
- [ ] **Step 3: Implement boundary bounce layout & CoreAnimation playback**
  - Add `.currentUpper`, `.currentLower`, `.currentSingle`, `PeriodBoundaryBounceSpec`, `boundaryBounceDistance`, and `makeBoundaryBounceSpec` in `PeriodSwipeTransitionLayout.swift`.
  - Add `activeBounceContentViewForTesting` and `playBoundaryBounce(...)` with opaque `backdropView` (`backgroundColor = backdropColor`, where `backdropColor = UIChartPalette.forScheme(resolvedScheme).background` resolved from `hostView`'s `ThemeController` + `traitCollection` so the exposed 24–34pt band matches `rasterizeKLineView`) and `CAKeyframeAnimation(keyPath: "transform.translation.y")` in `PeriodConveyorHostView`.
  - Update `PeriodSwipeTransitionController.performAnimatedSwitch` to trigger `performBoundaryBounce` when `!canStep(...)` and `!isReduceMotionEnabled()`, without calling `engine.switchPeriodCombo(direction:)`.
- [ ] **Step 4: Run targeted layout & Catalyst UIKit tests**
  - Run: `swift test --package-path ios/Contracts --filter PeriodSwipeTransitionLayoutTests`
  - Run: `cd ios/Contracts && xcodebuild test -scheme KlineTrainerContracts-Package -destination 'platform=macOS,variant=Mac Catalyst' -only-testing:KlineTrainerContractsTests/PeriodSwipeTransitionUIKitTests -derivedDataPath /tmp/derived-t2`
  - Expected: PASS.
- [ ] **Step 5: Commit Task 2**
  - Commit `PeriodSwipeTransitionLayout.swift`, `PeriodSwipeTransitionController.swift`, `PeriodSwipeTransitionLayoutTests.swift`, `PeriodSwipeTransitionUIKitTests.swift`.

---

### Task 3: Dual-Pane Surviving Period Viewport Continuity (`留屏周期保持视图与缩放比例不变`) [TDD]

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingEngine.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/TrainingEnginePinchTests.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/UI/PeriodSwipeTransitionUIKitTests.swift`

**Interfaces:**
- Produces: Period-scoped `preferredVisibleCountByPeriod: [Period: Int]` and dual surviving-panel viewport migration inside `TrainingEngine.switchPeriodCombo(direction:)`.
- Consumes: `PanLinkage`, `RenderStateBuilder.offsetBounds`, `PinchZoomModel.effectiveMaxVisibleCount`, `TrainingEngine.restoreDrawingSessionAfterPeriodChange()`.

- [ ] **Step 1: Write failing engine & conveyor continuity tests**
  - Update `TrainingEnginePinchTests.periodSwitchClampsVisibleCountToShortPeriodAndRestoresOnReturn` so surviving `.m60` preserves its own `80` instead of inheriting `.m15`'s `180`, while `.m15` restores `180` when swiped back into view.
  - Add tests in `TrainingEnginePinchTests.swift` covering:
    1. Dual swipe UP & DOWN in `.autoTracking` preserving per-period zoom and surviving panel's `visibleCount`.
    2. Dual swipe UP (`toLarger`) in `.freeScrolling` migrating `visibleCount`, `offset`, `.freeScrolling` to upper and aligning entering lower via `PanLinkage`.
    3. Dual swipe DOWN (`toSmaller`) in `.freeScrolling` migrating `visibleCount`, `offset`, `.freeScrolling` to lower and aligning entering upper via `PanLinkage`.
    4. Dual swipe mid-horizontal-overscroll (active deceleration) stopping animators, clearing `activeBounds`/`dragRaw`, and clamping surviving `offset` within `[minOffset, maxOffset]`.
    5. Dual swipe across asymmetric panel bounds clamping migrated `offset` safely to target slot's `offsetBounds`.
    6. Dual swipe in drawing mode (`drawingModeActive == true`) with historical `offset > 0` and custom zoom preserving surviving viewport, clearing pending anchors/selection (D31/D54), re-arming both panels to `.drawing(snapshot:)`, and syncing entering snapshot to surviving history.
  - Add end-to-end UIKit test in `PeriodSwipeTransitionUIKitTests.swift` verifying `upperView.renderState` post-up-swipe matches `lowerView.renderState` pre-swipe (`period`, `visibleCount`, `offset`, `visibleCandles`).
- [ ] **Step 2: Run targeted host & Catalyst tests to verify failure**
  - Run: `swift test --package-path ios/Contracts --filter TrainingEnginePinchTests`
  - Run: `cd ios/Contracts && xcodebuild test -scheme KlineTrainerContracts-Package -destination 'platform=macOS,variant=Mac Catalyst' -only-testing:KlineTrainerContractsTests/PeriodSwipeTransitionUIKitTests -derivedDataPath /tmp/derived-t3`
  - Expected: FAIL on surviving panel viewport continuity assertions.
- [ ] **Step 3: Implement period-scoped zoom preference & surviving viewport migration in `TrainingEngine.swift`**
  - Replace `preferredVisibleCount: (upper: Int, lower: Int)` with `preferredVisibleCountByPeriod: [Period: Int]` (`preferredVisibleCount(for:)` falls back to `RenderStateBuilder.defaultVisibleCount = 80`; updated in `handlePinchChanged` and `applyFocusPreservingPinch`).
  - Update `reconcileVisibleCountForCurrentPeriod` to read `preferredVisibleCount(for: ps.period)` and pass `offset: ps.offset`. Update `commitPeriodPairChange` comment (`:574`) to note that `commitPeriodPairChange` / order-change / return-to-dual paths retain reset semantics while `switchPeriodCombo` migrates the dual-pane surviving viewport.
  - Add `DualSurvivingViewportMigration`, `captureDualSurvivingMigration`, and `applyDualSurvivingMigration` helpers: after `.periodComboSwitched` resets mode to `.autoTracking`, `applyDualSurvivingMigration` uses `reduce(.panStarted)` + `reduce(.zoomApplied(visibleCount: clampedCount, offset: ...))` + `normalizeOffsetForCurrentBounds` to restore `.freeScrolling` with preserved offset (and aligns the entering panel via `.panStarted` + `propagateLinkage` when scrolled in history), while `restoreDrawingSessionAfterPeriodChange()` at the end calls `armRequiredPanelsForDrawing(tool)` to transition both panels into `.drawing(snapshot:)` when `drawingSession.drawingModeActive == true` (preserving `drawingModeActive ⇔ both .drawing`).
  - Keep `DrawingGestureSourceGuardTests` anchors (`next.upper != upperPanel.period` before `.periodComboSwitched`, `restoreDrawingSessionAfterPeriodChange()` at the end).
- [ ] **Step 4: Run full host test suite & Catalyst UIKit continuity test**
  - Run: `swift test --package-path ios/Contracts`
  - Run: `cd ios/Contracts && xcodebuild test -scheme KlineTrainerContracts-Package -destination 'platform=macOS,variant=Mac Catalyst' -only-testing:KlineTrainerContractsTests/PeriodSwipeTransitionUIKitTests -derivedDataPath /tmp/derived-t3`
  - Expected: All host tests PASS (0 warnings in `Sources/`), Catalyst UIKit continuity test PASS.
- [ ] **Step 5: Commit Task 3**
  - Commit `TrainingEngine.swift`, `TrainingEnginePinchTests.swift`, `PeriodSwipeTransitionUIKitTests.swift`.

---

### Task 4: Full Verification, Catalyst Baselines/Fixtures Update, Quality Check, Pre-PR Review & PR

- [ ] **Step 1: Host `swift test`**
  - Run: `swift test --package-path ios/Contracts`
  - Expected: 100% pass, 0 warnings in `Sources/`.
- [ ] **Step 2: Regenerate UIKit baseline & run clean Mac Catalyst `xcodebuild test`**
  - Run `python3 .github/scripts/uikit-expected-tests.py > .github/scripts/catalyst-uikit-baseline.txt`.
  - Clean `/tmp/derived`, `/tmp/catalyst.xcresult`, `/tmp/catalyst-build.log` and run `xcodebuild test -scheme KlineTrainerContracts-Package -destination 'platform=macOS,variant=Mac Catalyst' -only-testing:KlineTrainerContractsTests -derivedDataPath /tmp/derived -resultBundlePath /tmp/catalyst.xcresult`.
  - Update `.github/scripts/catalyst-total-baseline.txt`, `.github/scripts/fixtures/pass-main-current.log`, `.github/scripts/fixtures/all-passed.tests.json`, and `.github/scripts/catalyst-gate.test.sh` to match the real Mac Catalyst run.
  - Run `bash .github/scripts/catalyst-gate.sh /tmp/catalyst-build.log` (`GATE PASS`) and `bash .github/scripts/catalyst-gate.test.sh` (0 failures).
- [ ] **Step 3: iOS Simulator App build**
  - Run `xcodebuild build -project ios/KlineTrainer/KlineTrainer.xcodeproj -scheme KlineTrainer -destination 'generic/platform=iOS Simulator' -derivedDataPath /tmp/app-derived CODE_SIGNING_ALLOWED=NO`.
  - Expected: `** BUILD SUCCEEDED **`, 0 compiler/linker errors.
- [ ] **Step 4: Incremental static & complexity quality check**
  - Verify `QUALITY_VENV="/Users/maziming/Coding/Prj_Kline trainer/.venv"` exists (and check fallback if not) before running:
  - Run: `QUALITY_VENV="/Users/maziming/Coding/Prj_Kline trainer/.venv" ./scripts/quality-check.sh --incremental --swift --base origin/main --head HEAD --enforce-mode observe`
  - Verify `blocking=0` and inspect changed-scope complexity/findings; refactor any material regression and re-verify if needed.
- [ ] **Step 5: Commit baseline/fixture updates, run L2 Pre-PR review (`omp`), push & create PR**
  - Commit any remaining baseline/fixture/polish updates.
  - Run independent L2 Pre-PR review over `origin/main..HEAD` via `omp`, resolve any blockers, re-verify if code changes, push branch, and create PR targeting `main`.
