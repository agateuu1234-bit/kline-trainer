# D2a Implementation Plan: iPad Full-App Responsive Adaptation + Apple Pencil + External Keyboard Shortcuts

> **Design Spec**: [2026-12-10-d2a-ipad-adaptive-pencil-keyboard-design.md](../specs/2026-12-10-d2a-ipad-adaptive-pencil-keyboard-design.md)
> **Milestone**: D2a (iPad Phase 1 — single/dual pane adaptation; no multi-grid engine changes)
> **Minimum OS Compatibility**: `IPHONEOS_DEPLOYMENT_TARGET = 17.6` (`Package.swift` `.iOS(.v17)`), supporting 2017 iPad Pro (iPadOS 17.7) and iPad mini 7 (iPadOS 18+). Zero unguarded iOS 18+ APIs.

---

## Execution Order & TDD Strategy

Every behavioral rule lives in a platform-agnostic policy/state-machine module tested first via `swift test --package-path ios/Contracts`, followed by UIKit/SwiftUI integration and source-guard / Catalyst UIKit verification.

---

### Task 1 (Slice A / Req 1.1): iPad 4-Direction Rotation & Split View / Slide Over

**Step 1 — Write failing tests first**:
- `ios/Contracts/Tests/KlineTrainerContractsTests/App/AppOrientationPolicyTests.swift`:
  - Assert `AppOrientationPolicy.scope(..., deviceFamily: .padOrDesktop)` returns `.allOrientations` in all states (Home, Analytics, Modal, Training).
  - Assert `AppOrientationState` returns `.all` for `supportedOrientations` when `scope == .allOrientations`, `setScope(.allOrientations)` returns `nil`, and `requestManualToggle` returns `nil`.
  - Assert `OrientationMaskOptions.all` includes `.portrait`, `.portraitUpsideDown`, `.landscapeLeft`, `.landscapeRight`.
  - Preserve 100% of existing `.phone` assertions.
- `ios/Contracts/Tests/KlineTrainerContractsTests/App/LandscapeOrientationWiringSourceGuardTests.swift`:
  - Update `appTargetAndPbxprojEnableLandscapeStrictlyForIPhoneWithDelegateIsolation` (or rename clearly while preserving assertions) to assert:
    - `INFOPLIST_KEY_UISupportedInterfaceOrientations_iPhone` unchanged (`== 2`)
    - `INFOPLIST_KEY_UISupportedInterfaceOrientations_iPad = "UIInterfaceOrientationPortrait UIInterfaceOrientationPortraitUpsideDown UIInterfaceOrientationLandscapeLeft UIInterfaceOrientationLandscapeRight";` (`== 2`)
    - `INFOPLIST_KEY_UIRequiresFullScreen = NO;` (`== 2`)
    - `KlineTrainerApp.swift` delegate isolation assertions intact.

**Step 2 — Implement production code**:
- `ios/KlineTrainer/KlineTrainer.xcodeproj/project.pbxproj` (Debug & Release target blocks):
  - Set `INFOPLIST_KEY_UISupportedInterfaceOrientations_iPad` to all 4 orientations.
  - Set `INFOPLIST_KEY_UIRequiresFullScreen = NO;`.
  - Keep `IPHONEOS_DEPLOYMENT_TARGET = 17.6;` and `INFOPLIST_KEY_UISupportedInterfaceOrientations_iPhone` untouched.
- `ios/Contracts/Sources/KlineTrainerContracts/App/AppOrientationController.swift`:
  - Add `OrientationMaskOptions.portraitUpsideDown` (`1 << 3`) and `.all`.
  - Add `public enum AppDeviceFamily: Equatable, Sendable { case phone, padOrDesktop }`.
  - Add `AppOrientationScope.allOrientations`.
  - Add `deviceFamily: AppDeviceFamily = .phone` to `AppOrientationPolicy.scope(...)`: `.padOrDesktop` → `.allOrientations`; `.phone` → unchanged.
  - Update `AppOrientationState.supportedOrientations`, `setScope`, `requestManualToggle` for `.allOrientations`.
  - Update `uiInterfaceOrientationMask(for:)` to insert `.portraitUpsideDown`.
  - Add `public static var currentDeviceFamily: AppDeviceFamily` (`#if targetEnvironment(macCatalyst)` → `.padOrDesktop`; `#elseif canImport(UIKit)` → `UIDevice.current.userInterfaceIdiom == .pad ? .padOrDesktop : .phone`; `#else` → `.phone`).
  - Update `currentLandscapeIslandEdge()` to return `.none` when `currentDeviceFamily == .padOrDesktop`.
- `ios/Contracts/Sources/KlineTrainerContracts/App/AppRootView.swift`:
  - Pass `deviceFamily: AppOrientationController.currentDeviceFamily` into `AppOrientationPolicy.scope(...)` (preserving `desiredOrientationScope: AppOrientationScope` and all guarded symbols).

**Step 3 — Verify**:
`swift test --package-path ios/Contracts --filter "AppOrientationPolicyTests|LandscapeOrientationWiringSourceGuardTests"`

---

### Task 2 (Slice B / Req 1.2): Responsive Non-Training Views & iOS 17.6-Safe Sheets

**Step 1 — Write failing tests first**:
- `ios/Contracts/Tests/KlineTrainerContractsTests/UI/AdaptiveLayoutPolicyTests.swift`:
  - Home breakpoints: `320` (Slide Over) / `393` (iPhone) / `640` (<700) → `.compactSingleColumn`; `744` (iPad mini portrait) & `760` → `.centeredSingleColumn(maxWidth: 700)`; `820`, `1024`, `1133`, `1366` → `.twoColumn` with valid `leftColumnWidth`.
  - Analytics breakpoints: `gridColumns(forWidth: 320/393/699)` → `1`; `760/834/1133/1366` → `2`.
  - Settlement breakpoints: `< 600` → `.compactSingleColumn`, `600..<780` → `.centeredSingleColumn(maxWidth: 640)`, `>= 780` → `.twoColumn`, `confirmButtonMaxWidth` `nil` vs `420`.
  - Sheet sizing clamping: full-screen iPad vs Split View tight window clamping (`<= windowSize * 0.90`).

**Step 2 — Implement pure policy & UIKit bridge**:
- `ios/Contracts/Sources/KlineTrainerContracts/UI/AdaptiveLayoutPolicy.swift` (pure SwiftUI/CoreGraphics-compatible Foundation policy; no UIKit).
- `ios/Contracts/Sources/KlineTrainerContracts/UI/SheetPreferredSizeBridge.swift` (`#if canImport(UIKit)`):
  - `UIViewControllerRepresentable` walking `parent` / `next` responder chain up to nearest presented hosting `UIViewController` (`presentingViewController != nil`) and updating its `preferredContentSize` cleanly from `AdaptiveSheetSizing` when on `.padOrDesktop` with `.regular` horizontal size class. No `.presentationSizing` used.

**Step 3 — Wire non-training views & sheets**:
- `HomeView.swift` (keep `@State private var isPrivacyHidden = false`, zero `UserDefaults`, zero `settings.update`, zero `.popover(`):
  - Track container width via `.onGeometryChange(for: CGFloat.self)`.
  - `.twoColumn`: `HStack(alignment: .top, spacing: spacing)` with left column (`assetCard` + `equityCurve` + `ctaButtons`) and right column (`recentRecords`).
  - `.centeredSingleColumn(maxWidth:)`: center scroll content cleanly within `maxWidth`.
  - `.compactSingleColumn`: exact existing vertical layout.
- `AnalyticsView.swift` (keep pure SwiftUI — NO `import UIKit`, NO `!` force unwraps, preserve `.navigationBarBackButtonHidden(true)`):
  - Track container width via `.onGeometryChange`.
  - Full-width equity curve card + 2-column `LazyVGrid` for below-curve cards when `gridColumns == 2`, falling back to 1-column when `gridColumns == 1`, centered within `maxWidth: 1160`.
- `SettlementView.swift` (keep pure SwiftUI — NO `#if canImport(UIKit)`):
  - Track container width via `.onGeometryChange`.
  - `.twoColumn`: balanced left summary + right trade review/details; `.centeredSingleColumn`: centered card `maxWidth: 640`; confirm CTA capped `maxWidth: 420`.
- `AppRootView.swift` (no `.popover(`), `SettingsPanel.swift`, `SettingsCacheManagementView.swift`, `SettingsChartIndicatorsView.swift`, `TrainingPeriodQuickSheet.swift`, `TrainingIndicatorQuickSheet.swift`:
  - Attach `SheetPreferredSizeBridge(kind: ...)` at sheet boundaries (`AppRootView.sheetContent` for `.settlement` / `.settings`, plus `TrainingPeriodQuickSheet` / `TrainingIndicatorQuickSheet` paired with `.presentationDetents([.large])` gated cleanly on `horizontalSizeClass == .regular && AppOrientationController.currentDeviceFamily == .padOrDesktop` at the `TrainingView` sheet presentation site so iPad Slide Over keeps system detents).
  - Ensure `SettingsPanel` and `SettingsCacheManagementView` lay out cleanly with comfortable readable/form widths inside spacious iPad sheets without clipping or button overflow; note `SettingsChartIndicatorsView` (`SettingsPanel` child route via `ChartIndicatorsOverviewView`) already switches into its 2-column split mode (`width >= 520`) automatically inside the `720×760` `.settings` sheet container (verify zero clipping/overflow in Settings layout pass).

**Step 4 — Verify**:
`swift test --package-path ios/Contracts --filter "AdaptiveLayoutPolicyTests|TrackDAnalyticsSourceGuardTests|TrackDUIViewSourceGuardTests|AppCompositionRootSourceGuardTests|HomeViewSourceCompatTests"`

---

### Task 3 (Slice C / Req 1.3): iPad Training Layout + Height-Driven `0..4` Sub-Charts

**Step 1 — Write failing tests first**:
- `ios/Contracts/Tests/KlineTrainerContractsTests/Geometry/SubChartCapacityPolicyTests.swift`:
  - Verify `.compactPhone` returns `2` in dual and `4` in single regardless of height.
  - Verify `.largeTabletOrDesktop` with `panelHeight`: `nil → 4`, `420 → 4`, `360 → 4`, `320 → 3`, `280 → 3`, `220 → 2`, `180 → 2`, `140 → 1`, `110 → 1`, `90 → 0`, `0 → 0` across `.landscape` dual, `.portrait` dual, and single pane.
- `ios/Contracts/Tests/KlineTrainerContractsTests/UI/TrainingLayoutMetricsTests.swift`:
  - Update `largeTabletOrDesktop` landscape test (`1024×768`) to expect `dualPaneAxis == .horizontal`, `isCompactLandscape == false`, `showsManualRotationButton == false`, `singlePanePeriodBarHeight == 36`, `isWideTopBar == true`, `isSpaciousBottomBar == true`.
  - Add tests for iPad portrait (`744×1133`, `834×1112` → `dualPaneAxis == .vertical`, `singlePanePeriodBarHeight == 36`), iPad Split View (`deviceFamily: .padOrDesktop` with `isRegularWidthAndHeight: false` → `.largeTabletOrDesktop`, `isCompactLandscape == false`, `showsManualRotationButton == false`, `singlePanePeriodBarHeight == 36`, Slide Over `320×744` → `isWideTopBar == false`), and `DrawingStylePanelLayout` horizontal side-docking/auto-dodge/loupe suppression when `dualPaneAxis == .horizontal`.
  - Keep all `.phone` 2-arg tests passing unchanged (`singlePanePeriodBarHeight == SinglePanePeriodBarMetrics.height`).
- `ios/Contracts/Tests/KlineTrainerContractsTests/Render/DrawingStylePanelTests.swift` (or Catalyst UIKit section in `SubChartCapacityPolicyTests` / `ChartContainerView` test):
  - Add a Catalyst UIKit-gated assertion exercising `.largeTabletOrDesktop` horizontal dual-pane / `0..4` sub-chart rendering, crosshair sub-chart tracking, main/sub-chart indicator cycling, and bilateral bounce convergence so iPad-path behavior is directly verified in Task 6's Catalyst run.

**Step 2 — Implement production changes**:
- `ios/Contracts/Sources/KlineTrainerContracts/Geometry/SubChartCapacityPolicy.swift`:
  - Add `panelHeight: CGFloat? = nil` parameter to `maxVisibleSubCharts(...)` implementing `0..4` height tiers for `.largeTabletOrDesktop` while leaving `.compactPhone` untouched.
- `ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingLayoutMetrics.swift`:
  - Add `isWideTopBar` (`width >= 700`), `isSpaciousBottomBar` (`width >= 680`), and `deviceFamily: AppDeviceFamily = .phone` to `TrainingLayoutConfiguration.resolve`. `.phone` branch retains `SubChartCapacityPolicy.formFactor(isRegularWidthAndHeight:)` verbatim; `.padOrDesktop` short-circuits to `.largeTabletOrDesktop` with `isCompactLandscape = false`, `showsManualRotationButton = false`, `singlePanePeriodBarHeight = 36`, and `dualPaneAxis = width > height ? .horizontal : .vertical`.
  - Update `DrawingStylePanelLayout` (`resolvedLandscapeDockSide`, `shouldSuppressForLoupe`, `horizontalSideDockedPanelWidth`) so horizontal side-docking applies when `isCompactLandscape || dualPaneAxis == .horizontal`.
- `ios/Contracts/Sources/KlineTrainerContracts/Render/ChartContainerView.swift`:
  - Resolve `formFactor` using `AppOrientationController.currentDeviceFamily == .padOrDesktop` (with `.phone` preserving `SubChartCapacityPolicy.formFactor(isRegularWidthAndHeight:)`).
  - Pass `panelHeight: bounds.height` into `SubChartCapacityPolicy.maxVisibleSubCharts(...)`.
  - Keep `view.window?.bounds.size` and `SubChartCapacityPolicy.orientation(boundsSize: referenceSize)` inside `currentMaxVisibleSubCharts`.
  - Fix lines 575–579 in `syncPeriodSwipeProvider` to call `self.currentMaxVisibleSubCharts(for: view.bounds, view: view, engine: engine)` instead of hardcoding `.compactPhone`.
- `ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingView.swift`, `DrawingStylePanel.swift`, `DrawingTypeOverlay.swift`, `TradeActionBar.swift`, `DrawingModeBar.swift`, `ReviewControlBar.swift`, `TradeBoxView.swift`:
  - `TrainingView.layoutConfig`: pass `deviceFamily: AppOrientationController.currentDeviceFamily`.
  - Wide iPad top bar (`layoutConfig.formFactor == .largeTabletOrDesktop && layoutConfig.isWideTopBar`): clean horizontal spacing/proportions; narrow Split View falls back to standard non-compact vertical top bar (never `TrainingCompactLandscapeTopBar`).
  - Bottom bars preserve `.frame(height: BottomBarMetrics.height(isCompactLandscape: ...))` & `LandscapeSymmetricBottomBar`, centering inner action buttons within comfortable max width (`720pt`) when spacious.
  - `TradeBoxView` caps card width cleanly (`maxWidth: 440`) when non-compact in wide panels.
  - `DrawingStylePanel` & `ChartPanelsContainer`: support `isHorizontalSideDocked` cleanly without adding any `.padding(` to `DrawingStylePanel.swift` or disturbing any `DrawingStylePanelSourceGuardTests` / `TrainingViewShellSourceGuardTests` invariants.

**Step 3 — Verify**:
`swift test --package-path ios/Contracts --filter "SubChartCapacityPolicyTests|TrainingLayoutMetricsTests|DrawingStylePanelSourceGuardTests|TrainingViewShellSourceGuardTests"`

---

### Task 4 (Slice D / Req 1.4): Apple Pencil Full Gesture & Canvas Interaction Support

**Step 1 — Write failing tests first**:
- `ios/Contracts/Tests/KlineTrainerContractsTests/ChartEngine/ChartPencilGesturePolicyTests.swift`:
  - Verify `singleTouchAllowedKinds == [.direct, .pencil]`, `multiTouchAllowedKinds == [.direct]`.
  - Verify `longPressAllowableMovement == 18`, `shouldBeginScribbleOnCanvas == false`.
  - Verify `acceptsSingleTouchCandidate(.direct) == true`, `.pencil == true`, indirect/other rejected if added.
  - Under `#if canImport(UIKit)`: verify `ChartGestureArbiter.attach(to:)` configures `allowedTouchTypes` properly (`single`, `tap`, `longPress` accept direct+pencil; `twoFinger`, `pinch` accept direct-only), `longPress.allowableMovement == 18`, and `KLineView` installs a `UIScribbleInteraction` whose delegate `scribbleInteraction(_:shouldBeginAt:)` returns `false`.

**Step 2 — Implement production changes**:
- `ios/Contracts/Sources/KlineTrainerContracts/ChartEngine/ChartPencilGesturePolicy.swift` (pure platform-agnostic policy + `#if canImport(UIKit)` `[NSNumber]` helpers).
- `ios/Contracts/Sources/KlineTrainerContracts/ChartEngine/ChartGestureArbiter.swift`:
  - Configure `allowedTouchTypes` and `longPress.allowableMovement` inside `attach(to:)` (NOT touching `handleSinglePan`, preserving `DrawingGestureSourceGuardTests`).
  - Expose read-only test accessors if needed for UIKit recognizer inspection.
- `ios/Contracts/Sources/KlineTrainerContracts/Render/KLineView.swift`:
  - Conform `KLineView: UIScribbleInteractionDelegate` under `#if canImport(UIKit)` and attach `UIScribbleInteraction(delegate: self)` in `init(frame:)`, returning `ChartPencilGesturePolicy.shouldBeginScribbleOnCanvas` (`false`).
  - In `touchesBegan(_:with:)`, accept single touch when `t.type == .direct || t.type == .pencil`.

**Step 3 — Verify**:
`swift test --package-path ios/Contracts --filter "ChartPencilGesturePolicyTests|DrawingGestureSourceGuardTests"` *(Note: UIKit `#if canImport(UIKit)` assertions inside `ChartPencilGesturePolicyTests` compile only under iOS/Catalyst and are executed in Task 6's Mac Catalyst test run).*

---

### Task 5 (Slice E / Req 1.5): External Hardware Keyboard Shortcuts

**Step 1 — Write failing tests first**:
- `ios/Contracts/Tests/KlineTrainerContractsTests/UI/TrainingKeyboardShortcutPolicyTests.swift`:
  - Test every key: `Space` (normal/replay → `.holdOrObserve`, review → `.stepReviewForward`, disabled in BOTH review and normal/replay when `!canAdvance`), `↑` → `.switchPeriod(.toLarger)`, `↓` → `.switchPeriod(.toSmaller)`, `B` → `.openTradeBox(.buy)` (blocked when `!canBuySell || !canBuy`), `S` → `.openTradeBox(.sell)` (blocked when `!canBuySell || !canSell`), `Esc` priority (open trade box > crosshair > drawing mode > nil), `1`/`2` → `.selectActivePanel(.upper/.lower)` in dual-pane vs `nil` in single-pane.
  - Test strict suppression guards: `.command`/`.control`/`.option` modifiers → `nil`; `hasBlockingModalOrAlert == true` → `nil` (including quick sheets, `isRootModalActive == true`, all 14 `TrainingView` states, & `Esc`); `isTextInputActive == true` → `nil`; `isTradeBoxOpen == true` blocks all non-`Esc` keys.
  - Also test UIKit-bridge key command normalization / context wiring (including lowercase `"b"`/`"s"` + optional `.shift` handling so Caps/Shift does not break shortcut lookup without holding Cmd/Ctrl/Opt).

**Step 2 — Implement production changes**:
- `ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingKeyboardShortcutPolicy.swift` (pure platform-agnostic router & context).
- `ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingKeyboardShortcutBridge.swift` (`#if canImport(UIKit)`):
  - `ResponderHostView` (`canBecomeFirstResponder`) + `TrainingKeyboardShortcutHostController` with `UIKeyCommand`s (`wantsPriorityOverSystemBehavior = true`, handling lowercase `"b"`/`"s"` and case-normalized `modifierFlags` for `Shift`), live `UITextInput` first-responder check, `viewDidAppear` claim, async re-acquisition on suppression clear, `resignFirstResponder()` on `isSuppressed`, and cleanup in `dismantleUIViewController`.
- `ios/Contracts/Sources/KlineTrainerContracts/UI/TradeBoxView.swift`:
  - Add optional `onQtyFocusChanged: ((Bool) -> Void)? = nil` (default `nil`), reporting `qtyFocused` changes and `false` on `onDisappear`.
- `ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingView.swift` & `AppRootView.swift`:
  - Add `isRootModalActive: Bool = false` parameter on `TrainingView.init` (default `false`), wired from `AppRootView.swift` as `router.activeModal != nil` (with source-level test confirming `AppRootView` forwards `isRootModalActive: router.activeModal != nil` to `TrainingView`).
  - Compute `hasBlockingKeyboardModal` from all 14 `TrainingView` alert/sheet/popover states + `isRootModalActive`.
  - Attach `.background(TrainingKeyboardShortcutBridge(...))` outside `DrawingStylePanelSourceGuardTests`'s sliced block and execute resolved `TrainingKeyboardAction` via existing handlers.

**Step 3 — Verify**:
`swift test --package-path ios/Contracts --filter "TrainingKeyboardShortcutPolicyTests|DrawingStylePanelSourceGuardTests|TrainingViewShellSourceGuardTests"`

---

### Task 6: Full Local Verification, Independent L2 Pre-PR Review & PR CI

1. **Full host suite**: `swift test --package-path ios/Contracts`
2. **Sync Catalyst gate baselines (required whenever new swift-testing / UIKit-gated tests are added)**:
   - Regenerate `.github/scripts/catalyst-uikit-baseline.txt` via `python3 .github/scripts/uikit-expected-tests.py > .github/scripts/catalyst-uikit-baseline.txt`.
   - Update `.github/scripts/catalyst-total-baseline.txt` to match the new Catalyst `swift-testing` total count once run, and document the intentional baseline sync in the PR description per `catalyst-gate.sh` protocol.
   - Run `bash .github/scripts/catalyst-gate.test.sh` to verify self-consistency between UIKit source tests and `catalyst-uikit-baseline.txt`.
3. **Mac Catalyst tests + warning gate**:
   ```bash
   xcodebuild test \
     -scheme KlineTrainerContracts-Package \
     -destination 'platform=macOS,variant=Mac Catalyst' \
     -only-testing:KlineTrainerContractsTests \
     -derivedDataPath /tmp/derived \
     -resultBundlePath /tmp/catalyst.xcresult | tee /tmp/catalyst-build.log
   bash .github/scripts/catalyst-gate.sh /tmp/catalyst-build.log
   ```
4. **Generic iOS Simulator app build**:
   `xcodebuild build -project ios/KlineTrainer/KlineTrainer.xcodeproj -scheme KlineTrainer -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO`
4. **Concrete iPad Simulator build**:
   Find an available iPad simulator via `xcrun simctl list devices available` and run `xcodebuild build` targeting its simulator UDID.
5. **Scope & red-line audit**: verify zero backend edits, zero `CONTRACT_VERSION` edits, zero untracked mockups staged, zero unguarded iOS 18+ APIs, zero compiler warnings in `Sources/`.
6. **Commit + L2 Pre-PR Review** via `omp` (`review-routing`); resolve any blockers, re-verify if edited, record `FINAL_SHA`.
7. **Push branch, open PR, confirm all 4 CI checks green**, and deliver concise report + non-programmer Chinese real-device acceptance checklist.
