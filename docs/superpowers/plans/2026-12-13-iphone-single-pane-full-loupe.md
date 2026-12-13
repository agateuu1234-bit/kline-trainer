# iPhone Single-Pane Full-Screen Drawing Loupe Alignment Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Align iPhone single-pane (`.single`) drawing magnifier loupe dimensions, vertical/horizontal auto-dodge geometry, and rotation safe-area hardening with iPad (`.padOrDesktop`) across portrait and landscape orientations.

**Architecture:** Unify `DrawingLoupeLayout.singlePaneLoupeFrame` in `DrawingLoupeGeometry+SinglePane.swift` to share a single portrait (`fullWidth × 1/3 height`, `.topFullWidth`/`.bottomFullWidth` with `20pt` vertical hysteresis) and landscape (`1/3 width × fullHeight`, `.topLeft`/`.topRight` with `20pt` horizontal hysteresis) implementation across `.phone` and `.padOrDesktop` while keeping existing public signatures source-compatible. Add `DrawingLoupeLayout.resolvedSinglePanelFrame` and wire `singlePanePeriodBarHeight` into `DrawingLoupeHostView` so `.single` mode resists stale pre-rotation frames during 180° Dynamic Island flips and 90° orientation changes without touching dual-pane `.dual` logic in `DrawingLoupeGeometry.swift`.

**Tech Stack:** Swift 6.0 / SwiftPM (`KlineTrainerContracts`), CoreGraphics, UIKit, SwiftUI, Swift Testing (`Testing`), Mac Catalyst `xcodebuild` gate.

**Source Requirements / Spec Reference:** User requirements anchored on `origin/main` (`1a18fd119771d99870f83fab91a64f40d080c265`, PR #285) and existing iPad single-pane geometry in `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingLoupeGeometry+SinglePane.swift`.

## Global Constraints
- Base branch: latest `origin/main` (containing `1a18fd119771d99870f83fab91a64f40d080c265`); work on dedicated branch `feat/iphone-single-pane-full-loupe`.
- `.agc/` remains untracked and uncommitted.
- Zero edits to: `backend/`, `CONTRACT_VERSION.json`, `ios/Contracts/Package.resolved`, `ios/Contracts/Package.swift`, `ios/KlineTrainer/KlineTrainer.xcodeproj/project.pbxproj`, and `DrawingLoupeGeometry.swift`.
- Preserve `IPHONEOS_DEPLOYMENT_TARGET = 17.6` (`.iOS(.v17)`) and zero unguarded iOS 18 APIs.
- Preserve public API compatibility of `DrawingLoupeLayout.singlePaneLoupeFrame(panelFrame:fingerPointInPanel:topSafeInset:previousCorner:deviceFamily:)`, `LoupeCorner`, `DrawingLoupeHostView`, and `DrawingStylePanelLayout.shouldSuppressForLoupe`.
- Zero regressions to PR #285 dual-pane loupe (`.dual`), iPad single/dual-pane loupe, or PR #283 `shouldSuppressForLoupe` / style panel dodge / shield recovery / swipe guard.

## Review Focus
1. **CoreGraphics negative-size trap:** `CGRect.width`/`height` returns `abs(size.width)`/`abs(size.height)`. Both `singlePaneLoupeFrame` and `resolvedSinglePanelFrame` MUST validate `!rect.isNull && rect.origin.x.isFinite && rect.origin.y.isFinite && rect.size.width.isFinite && rect.size.height.isFinite && rect.size.width > 0 && rect.size.height > 0` before any calculation.
2. **Portrait vertical exhaustion & finite overflow:** Extremely small portrait height (`availableVertical <= 0`), huge `topSafeInset` (`>= panelFrame.height - bottomInset - 4`), or near-`greatestFiniteMagnitude` origins must fail closed to `(.zero, .topFullWidth)` without producing negative sizes or non-finite frame coordinates.
3. **Square panel classification (`width == height`):** Panels with `panelFrame.size.width <= panelFrame.size.height` follow the portrait full-width × 1/3 height path (`horizontalInset = 6pt`).
4. **180° Dynamic Island flip & 90° rotation stale `upperFrame`/`lowerFrame` in `.single`:** `DrawingLoupeHostView` `.single` branch must resolve `visibleFrame` via `DrawingLoupeLayout.resolvedSinglePanelFrame` using `container.bounds`, `horizontalLeadingInset`, `horizontalTrailingInset`, and `singlePanePeriodBarHeight`, preventing loupe overflow into safe areas or period bar during rotation frames.
5. **Corner hysteresis reset & style panel suppression/shield recovery:** Degenerate `.zero` or hidden/nil loupe states in `.single` must reset `previousSinglePaneCorner = nil`, and `shouldSuppressForLoupe` must suppress the style panel (clearing shields) while active and restore shields cleanly with zero stale opposite-panel shield when released.

---

### Task 1: Unified Single-Pane Loupe Geometry & Safe-Area Frame Resolution (TDD)

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingLoupeGeometry+SinglePane.swift`
- Test: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingLoupeSinglePaneTests.swift`

**Interfaces:**
- Keeps `DrawingLoupeLayout.singlePaneLoupeFrame(panelFrame: CGRect, fingerPointInPanel: CGPoint?, topSafeInset: CGFloat = 24, previousCorner: LoupeCorner? = nil, deviceFamily _: AppDeviceFamily = .phone) -> (frame: CGRect, corner: LoupeCorner)` (note Swift parameter syntax `deviceFamily _: Type` preserves the external argument label `deviceFamily:` for all labeled callers in `DrawingLoupeView.swift` and `DrawingLoupeSinglePaneTests.swift` while ignoring the parameter inside the body, matching `loupeFrame` in `DrawingLoupeGeometry.swift:202-203`).
- Produces `DrawingLoupeLayout.resolvedSinglePanelFrame(panelFrame: CGRect?, containerBounds: CGRect, horizontalLeadingInset: CGFloat = 0, horizontalTrailingInset: CGFloat = 0, topBarHeight: CGFloat = 0) -> CGRect?`:
  - `leading = (horizontalLeadingInset.isFinite && horizontalLeadingInset > 0) ? horizontalLeadingInset : 0`
  - `trailing = (horizontalTrailingInset.isFinite && horizontalTrailingInset > 0) ? horizontalTrailingInset : 0`
  - `barH = (topBarHeight.isFinite && topBarHeight > 0) ? topBarHeight : 0`
  - `baseX = containerBounds.minX + leading`, `baseY = containerBounds.minY + barH`, `availW = containerBounds.size.width - leading - trailing`, `availH = containerBounds.size.height - barH`
  - If `panelFrame` passes `isValidPositiveSingleRect`, and either `containerBounds` is invalid (`!hasValidContainer` passthrough) or `CGRect(x: baseX, y: baseY, width: availW, height: availH).insetBy(dx: -2, dy: -2).contains(frame)` (with `availW > 0, availH > 0`), return `frame`.
  - Otherwise synthesize `CGRect(x: baseX, y: baseY, width: availW, height: availH)` if `hasValidContainer && availW > 0 && availH > 0` (all finite), else `nil`.
- Fail-closed corners pinned: pre-orientation invalid `panelFrame` (`!isValidPositiveSingleRect`) and portrait degenerate `panelFrame` return `(.zero, .topFullWidth)`; landscape degenerate `panelFrame` returns `(.zero, .topLeft)`.

- [ ] **Step 1 (RED): Update & expand `DrawingLoupeSinglePaneTests.swift` first**
  - Update portrait tests (`cornerAvoidanceAndHysteresis`, `singlePaneLoupeClearsLegendBandAndAvoidsTopPeriodBarContainer`) to assert full-width (`panel.width - 12`) × 1/3 height (`min(floor(panel.height / 3.0), max(0, availableVertical))`), vertical auto-dodge `.bottomFullWidth` ⇄ `.topFullWidth` around `midY` with `20pt` hysteresis, and nil-finger `.topFullWidth`.
  - Update `safeVerticalPlacementAndFailClosedBounds` to assert portrait nil-finger `(.topFullWidth, minY == 44, width == 378, height == 200)` and comprehensive fail-closed matrix (`.zero`, `.null`, `NaN`, `Infinity`, negative `size.width`/`size.height`, degenerate widths/heights `<= 12`, `availableVertical <= 0`, huge origin overflow) returning `frame == .zero` (and pinning corner `.topFullWidth` for portrait/pre-orientation invalid rects and `.topLeft` for landscape degenerate `height <= 12`) for both `.phone` and `.padOrDesktop`.
  - Update landscape tests (`landscapeSinglePaneLoupeBoundsAndHysteresis`, `landscapeSinglePaneLoupeDeviceMatrixAndInvariance`) to assert `1/3` width (`floor(panel.width / 3.0)` with deadband cap) × full height (`panel.height - 12`), `y = panel.minY + 6`, `.topRight` ⇄ `.topLeft` with `20pt` hysteresis around panel-local `midX`, including Dynamic Island inset origin (`x: 59, y: 24, width: 793, height: 287`), while preserving the dual-pane `loupeFrame` invariance check.
  - Add parity test verifying `.phone` and `.padOrDesktop` return identical `(frame, corner)` across portrait, square (`400x400`), and landscape matrices.
  - Add unit tests for `DrawingLoupeLayout.resolvedSinglePanelFrame` covering valid containment, 180° Dynamic Island flip with stale `panelFrame`, 90° rotation with stale `panelFrame`, `nil` `panelFrame` synthesis respecting `topBarHeight`, `.zero` `containerBounds` passthrough, and degenerate insets returning `nil`.

- [ ] **Step 2: Run unit tests to verify RED**
  - Run: `swift test --package-path ios/Contracts --filter DrawingLoupeSinglePaneTests`
  - Expected: FAIL (old `179x180` / `0.78` behavior and missing `resolvedSinglePanelFrame`).

- [ ] **Step 3 (GREEN): Implement unified geometry in `DrawingLoupeGeometry+SinglePane.swift`**
  - Add `isValidPositiveSingleRect(_:)` checking `!rect.isNull`, finite origin/size, and `rect.size.width > 0 && rect.size.height > 0`.
  - Unify `singlePaneLoupeFrame` for `.phone` and `.padOrDesktop` into `portraitSinglePaneLoupeFrame` (`width <= height`) and `landscapeSinglePaneLoupeFrame` (`width > height`), adding finite-coordinate overflow guards before returning `CGRect`.
  - Add `resolvedSinglePanelFrame(panelFrame:containerBounds:horizontalLeadingInset:horizontalTrailingInset:topBarHeight:)` mirroring `resolvedDualPanelFrames` containment/synthesis.

- [ ] **Step 4: Run unit tests to verify GREEN**
  - Run: `swift test --package-path ios/Contracts --filter DrawingLoupeSinglePaneTests`
  - Expected: PASS (all cases in `DrawingLoupeSinglePaneTests`).

---

### Task 2: Harden `DrawingLoupeHostView` `.single` Safe-Area Resolution & `TrainingView` Wiring

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/DrawingLoupeView.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingView.swift`
- Test: `ios/Contracts/Tests/KlineTrainerContractsTests/Render/DrawingLoupeIntegrationTests.swift`

**Interfaces:**
- Consumes `DrawingLoupeLayout.resolvedSinglePanelFrame(...)` from Task 1.
- Adds `var singlePanePeriodBarHeight: CGFloat = 0` to `DrawingLoupeHostView` and `DrawingLoupeHostView.Coordinator` (defaulting to `0` to preserve existing initializer/test compatibility).

- [ ] **Step 1 (RED): Update & add UIKit integration tests in `DrawingLoupeIntegrationTests.swift`**
  - In `padLoupeHostViewAllModesAndAxisTransitions`, set `container.frame = CGRect(x: 0, y: 0, width: 1112, height: 676)` before landscape single-pane check so `container.bounds` contains `landscapeSingle`.
  - Update `phoneDualPaneLoupeHostFillsFullOppositePanelAndRespectsSafeInsets` (rename display string accurately and update single-pane transition check from `179x180` to `378x200`).
  - Add `@Test("iPhone 竖/横单周期 DrawingLoupeHostView 全屏尺寸、自动避让、180°安全区翻转与样式面板压制恢复") func phoneSinglePaneLoupeHostFullSizeAvoidanceSafeAreaAndSuppression()`:
    - Portrait single-pane (`container = CGRect(x: 0, y: 0, width: 390, height: 660)`, `singlePanePeriodBarHeight = 30`, `upperFrame = CGRect(x: 0, y: 30, width: 390, height: 630)`): upper finger `(120, 120)` → `.bottomFullWidth` (`378x210`), hysteresis `midY + 19` stays bottom, `midY + 21` flips `.topFullWidth` clearing `30 + 28 = 58`.
    - Compact landscape single-pane (`container = CGRect(x: 0, y: 0, width: 844, height: 320)`, `leading = 59`, `trailing = 0`, `singlePanePeriodBarHeight = 24`, `upperFrame = CGRect(x: 59, y: 24, width: 785, height: 296)`): left finger `(100, 140)` → `.topRight` (`261x284`), right finger `(650, 140)` → `.topLeft` (`minX == 65`, `height == 284`).
    - 180° Dynamic Island flip (`leading = 0`, `trailing = 59`) with stale `upperFrame = CGRect(x: 59, y: 24, width: 785, height: 296)`: verify loupe stays inside `[6, 844 - 59 - 6]` horizontally and clears period bar (`minY == 30`, `height == 284`).
    - 90° rotation to portrait (`container.frame = CGRect(x: 0, y: 0, width: 390, height: 660)`, `leading = 0, trailing = 0, bar = 30`) with stale landscape `upperFrame = CGRect(x: 59, y: 24, width: 785, height: 296)` via `container.setNeedsLayout(); container.layoutIfNeeded()`: verify `onBoundsChange` re-layouts loupe to `378x210`.
    - Style panel suppression & shield recovery in iPhone single-pane (`ChartPanelsContainer` + `DrawingStylePanelLayout.shouldSuppressForLoupe`): active loupe clears shields; releasing loupe hides container and restores `.upper` shield with zero `.lower` stale shield.

- [ ] **Step 2 (GREEN): Wire `singlePanePeriodBarHeight` and `resolvedSinglePanelFrame` in `DrawingLoupeView.swift` & `TrainingView.swift`**
  - In `DrawingLoupeHostView` and `DrawingLoupeHostView.Coordinator`, add `singlePanePeriodBarHeight: CGFloat = 0` and sync it in `makeCoordinator`, `makeUIView`, `updateUIView`.
  - In `Coordinator.apply(_:)` `case .single(let visiblePanel):`, resolve `visibleFrame` via `DrawingLoupeLayout.resolvedSinglePanelFrame(panelFrame: visiblePanel == .upper ? upperFrame : lowerFrame, containerBounds: container.bounds, horizontalLeadingInset: horizontalLeadingInset, horizontalTrailingInset: horizontalTrailingInset, topBarHeight: singlePanePeriodBarHeight)`. Reset `previousSinglePaneCorner = nil` whenever `resolvedSinglePanelFrame` returns `nil` or `frame == .zero`.
  - In `ChartPanelsContainer.body` (`TrainingView.swift`), pass `singlePanePeriodBarHeight: singlePanePeriodBarHeight` to `DrawingLoupeHostView`.

---

### Task 3: Full Local Verification & Catalyst CI Baseline/Fixture Synchronization

**Files:**
- Modify: `.github/scripts/catalyst-uikit-baseline.txt`
- Modify: `.github/scripts/catalyst-total-baseline.txt`
- Modify: `.github/scripts/fixtures/all-passed.tests.json`
- Modify: `.github/scripts/fixtures/pass-main-current.log`
- Modify: `.github/scripts/catalyst-gate.test.sh`
- Modify: `docs/superpowers/acceptance/2026-09-01-finalize-alert-truthful-exit.md`

- [ ] **Step 1: Run host SwiftPM full test suite**
  - `swift test --package-path ios/Contracts` (expect 0 failures).
- [ ] **Step 2: Regenerate UIKit baseline and run cold Mac Catalyst test suite**
  - `python3 .github/scripts/uikit-expected-tests.py > .github/scripts/catalyst-uikit-baseline.txt`
  - `rm -rf /tmp/derived /tmp/catalyst.xcresult /tmp/catalyst-build.log`
  - From `ios/Contracts`: `set -o pipefail && xcodebuild test -scheme KlineTrainerContracts-Package -destination 'platform=macOS,variant=Mac Catalyst' -only-testing:KlineTrainerContractsTests -derivedDataPath /tmp/derived -resultBundlePath /tmp/catalyst.xcresult 2>&1 | tee /tmp/catalyst-build.log`
- [ ] **Step 3: Sync baselines & real Catalyst fixtures**
  - Update `catalyst-total-baseline.txt`, `all-passed.tests.json` (via `catalyst-result-tests.sh /tmp/catalyst.xcresult`), trimmed `pass-main-current.log`, `catalyst-gate.test.sh` live baseline note & assertion, and `docs/superpowers/acceptance/2026-09-01-finalize-alert-truthful-exit.md`.
- [ ] **Step 4: Run all remaining verification gates**
  - `bash .github/scripts/catalyst-gate.sh /tmp/catalyst-build.log` (`GATE PASS`, 0 `Sources/` warnings)
  - `bash .github/scripts/catalyst-gate.test.sh` (`0 失败`)
  - `xcodebuild build -project ios/KlineTrainer/KlineTrainer.xcodeproj -scheme KlineTrainer -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO` (`** BUILD SUCCEEDED **`)
  - Commit branch changes, verify boundary diff (`git diff --name-only origin/main..HEAD`), and run:
    `QUALITY_VENV="/Users/maziming/Coding/Prj_Kline trainer/.venv" ./scripts/quality-check.sh --incremental --swift --base origin/main --head HEAD --enforce-mode observe` (0 new `Sources/` findings).
