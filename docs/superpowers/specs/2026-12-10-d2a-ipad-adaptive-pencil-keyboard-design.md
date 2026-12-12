# D2a Design Specification: iPad Full-App Responsive Adaptation + Apple Pencil + External Keyboard Shortcuts

- **Milestone**: D2a (iPad Phase 1 — single/dual pane responsive adaptation, no multi-grid engine changes)
- **Date**: 2026-12-10
- **Branch**: `feat/d2a-ipad-adaptive-pencil-keyboard` (branched from `origin/main`)
- **Minimum OS Target**: `IPHONEOS_DEPLOYMENT_TARGET = 17.6` (`Package.swift` `.iOS(.v17)`), covering **2017 iPad Pro (max iPadOS 17.7)** and **iPad mini 7 (iPadOS 18+)**. Zero unguarded iOS 18+ APIs permitted.

---

## 1. Scope & Hard Boundaries

### In Scope
1. **1.1**: iPad 4-direction rotation & Split View / Slide Over multitasking across the entire app, with iPhone behavior preserved without regression.
2. **1.2**: Responsive width-driven layouts for non-training screens (`HomeView`, `AnalyticsView`, `SettlementView`) and spacious iOS 17.6-compatible sheets for Settings & Quick Sheets (`SettingsPanel`, `SettingsCacheManagementView`, `SettingsChartIndicatorsView`, `TrainingPeriodQuickSheet`, `TrainingIndicatorQuickSheet`).
3. **1.3**: iPad dual-pane (horizontal landscape / vertical portrait) & single-pane (`1×1`) training layout with panel-height-driven dynamic sub-chart capacity (`0..4`), spacious bars (`TopBar`, `TradeActionBar`, `DrawingModeBar`, `ReviewControlBar`, `TradeBoxView`), zero Dynamic Island horizontal safe-area offsets on iPad, and full convergence of drawing shields, dual-pane style panel auto-dodge, loupe suppression, crosshair sub-chart tracking, main/sub-chart indicator cycling, and bilateral bounce.
4. **1.4**: Full Apple Pencil support across the 5 touch/stylus chart interactions (drawing placement & tools, horizontal pan + inertia/bounce, vertical swipe period switching + bounce, long-press crosshair into main & sub-charts, drawing node drag/select/edit & loupe positioning), with `UIScribbleInteraction` suppressed on the K-line canvas while keeping text-input fields unaffected. Apple Pencil double-tap (`UIPencilInteraction`) and Pencil Pro squeeze (iOS 18+) are explicitly out of scope for D2a.
5. **1.5**: External hardware keyboard shortcuts on `TrainingView` (`Space`, `↑`, `↓`, `B`, `S`, `Esc`, `1`, `2`) backed by a pure platform-agnostic router and strict text-input / modal-blocking conflict guards (active whenever a hardware keyboard is attached, including iPad or paired iOS keyboards).

### Out of Scope / Non-Negotiables
- Do NOT alter `TrainingEngine`'s 2-panel model (multi-grid `4/6/9` is deferred to D2b).
- Zero backend changes, zero `CONTRACT_VERSION` changes, zero commits of untracked mockups.
- Preserve blind-test anti-spoiler guarantees and P&L formatting without `+/-` prefixes.
- Zero compiler warnings in `ios/Contracts/Sources/` (enforced by `.github/scripts/catalyst-gate.sh`).

### Source-Guard Contracts (Preserved vs Deliberately Updated)
- **Preserved Invariants**:
  - `TrackDAnalyticsSourceGuardTests`: `AnalyticsView.swift` must remain pure SwiftUI (NO `import UIKit`, NO `!` force unwraps, preserve `.navigationBarBackButtonHidden(true)`).
  - `SettlementView.swift`: remain pure SwiftUI (NO `#if canImport(UIKit)`); attach sheet-sizing bridges at the `AppRootView.swift` sheet call site.
  - `TrackDUIViewSourceGuardTests`: `HomeView.swift` retains `@State private var isPrivacyHidden = false`, zero `UserDefaults`, zero `settings.update`, zero `.popover(`. `AppRootView.swift` retains zero `.popover(`.
  - `DrawingStylePanelSourceGuardTests`: `DrawingStylePanel.swift` retains ZERO `.padding(` anywhere (including `.padding(...)` spellings), unique `.contentShape(Rectangle())` → `.onTapGesture {}` → `.accessibilityIdentifier("drawingStylePanel")`, and two exact `DrawingTypeOverlay(activeTool: session.activeDrawingTool, isDrawMode: session.mode == .draw,` calls. `TrainingView.swift` preserves exact `.onChange` sequence (`drawingModeActive` → `typeRowExpanded` → `stylePanelPosition` → `landscapeStylePanelSide` → `isPolylineDraftActive` → `isTextEditingActive` → `globalTickIndex`), `stylePanelPosition == .top ? .top : .bottom`, and `DrawingShieldFrameKey.self` before `.padding(.horizontal, 8)` / `.padding(.vertical, 8)` — new modifiers like `TrainingKeyboardShortcutBridge` must be appended outside `callSiteMeasuresBeforePadding`'s sliced block.
  - `TrainingViewShellSourceGuardTests`: all 4 bottom bars retain `.frame(height: BottomBarMetrics.height(isCompactLandscape: ...))`; `LandscapeSymmetricBottomBar` retains its HStack/non-ZStack structure; `TrainingView.swift` preserves `showsDrawingShell`, `showsActivePanelHighlight`, `.toolbar(layoutConfig.isCompactLandscape ? ...`, `.statusBarHidden(...)`, and `.ignoresSafeArea(.container, edges: layoutConfig.isCompactLandscape ? [.horizontal, .bottom] : [])`.
  - `DrawingGestureSourceGuardTests`: `ChartGestureArbiter.handleSinglePan` remains free of `drawingMode` / `panPolicyInDrawingMode` tokens.
  - `ChartContainerView.swift`: `currentMaxVisibleSubCharts` keeps `view.window?.bounds.size` and `SubChartCapacityPolicy.orientation(boundsSize: referenceSize)` required by `LandscapeOrientationWiringSourceGuardTests`.
- **Deliberately Updated Contracts for D2a**:
  - `LandscapeOrientationWiringSourceGuardTests`: update `INFOPLIST_KEY_UISupportedInterfaceOrientations_iPad` expectation from portrait-only to all 4 orientations (preserving the iPhone 3-orientation check, `KlineTrainerApp.swift` delegate check, and keeping `INFOPLIST_KEY_UIRequiresFullScreen = YES` × 2 so programmatic manual rotation toggles work cleanly on iPad under Portrait Lock).
  - `TrainingLayoutMetricsTests`: update `largeTabletOrDesktop` landscape test (`1024×768`) to expect `dualPaneAxis == .horizontal`, add iPad portrait (`744×1133`, `dualPaneAxis == .vertical`, `isWideTopBar == false`, `showsManualRotationButton == true`), Split View / compact width (`isWideTopBar == false`, `isSpaciousBottomBar == false`), and `PadBottomBarSlot` tests, preserving all phone tests.
  - `SubChartCapacityPolicyTests`: extend with `panelHeight` tests covering `0..4` dynamic sub-charts on `.largeTabletOrDesktop` while preserving all `.compactPhone` tests.

---

## 2. Core Architectural Principle: Device Family vs Window Logical Size

On iPadOS Split View (`1/3` or `1/2`) and Slide Over (`320pt`), SwiftUI's `horizontalSizeClass` becomes `.compact`, so `horizontalSizeClass == .regular && verticalSizeClass == .regular` evaluates to `false`.

D2a separates device capabilities from responsive window sizing:
1. **`AppDeviceFamily` (`.phone` vs `.padOrDesktop`)** — derived from `UIDevice.current.userInterfaceIdiom == .pad` (or `#if targetEnvironment(macCatalyst)`):
   - Governs iPad 4-way orientation scope, hiding the iPhone manual rotation button, never entering iPhone `isCompactLandscape`, keeping zero Dynamic Island horizontal safe-area insets on iPad, and using height-driven dynamic sub-chart capacity even inside compact Split View windows.
   - When `deviceFamily == .phone`, both `TrainingLayoutConfiguration` and `ChartContainerView` preserve the **exact existing size-class expression** (`SubChartCapacityPolicy.formFactor(isRegularWidthAndHeight: isRegularWidthAndHeight)`) verbatim, ensuring zero behavioral regression across all iPhones (including regular×regular edge cases).
2. **Actual Window / Panel Logical Dimensions (`CGSize` / `CGFloat`)** — measured dynamically via `.onGeometryChange` and `UIView.bounds`:
   - Governs Home / Analytics / Settlement breakpoints, iPad top/bottom bar layout adaptation, dual-pane axis (`width > height` → `.horizontal`, else `.vertical`), and dynamic `0..4` sub-chart cap from live panel height.

---

## 3. Detailed Design per Requirement

### 3.1 iPad 4-Direction Rotation & Full-Screen Manual Toggle (`1.1`)
- **`ios/KlineTrainer/KlineTrainer.xcodeproj/project.pbxproj`** (Debug & Release target settings):
  - `INFOPLIST_KEY_UISupportedInterfaceOrientations_iPad = "UIInterfaceOrientationPortrait UIInterfaceOrientationPortraitUpsideDown UIInterfaceOrientationLandscapeLeft UIInterfaceOrientationLandscapeRight";`
  - `INFOPLIST_KEY_UIRequiresFullScreen = YES;` (per user decision: allows programmatic `↻ 横屏 / ↩ 竖屏` rotation toggles even when iPad system Portrait Lock is active, while supporting all 4 physical orientations when unlocked).
  - Keep `INFOPLIST_KEY_UISupportedInterfaceOrientations_iPhone` and target-level `IPHONEOS_DEPLOYMENT_TARGET = 17.6` untouched.
- **`AppOrientationController.swift`** (complete mask & delegate wiring):
  - `OrientationMaskOptions`: add `public static let portraitUpsideDown = OrientationMaskOptions(rawValue: 1 << 3)` and `public static let all: OrientationMaskOptions = [.portrait, .portraitUpsideDown, .landscapeLeft, .landscapeRight]`.
  - `AppDeviceFamily`: `public enum AppDeviceFamily: Equatable, Sendable { case phone, padOrDesktop }`.
  - `AppOrientationScope`: add `.allOrientations`.
  - `AppOrientationPolicy.scope(isTrainingActive:isAnalyticsPresented:hasActiveModal:deviceFamily: AppDeviceFamily = .phone)`:
    - `.padOrDesktop` → always returns `.allOrientations` across Home, Analytics, Settings, Settlement, Review, Replay, Normal Training, and Modals.
    - `.phone` → preserves exact existing logic (`.trainingAllowLandscape` when training active and no modal/analytics, else `.portraitOnly`).
  - `AppOrientationState`:
    - `supportedOrientations`: switch on `scope`:
      - `.allOrientations` → respects `manualPreference` (`.automatic` → `.all`, `.forcedLandscape` → `.landscape`, `.forcedPortrait` → `.portrait`).
      - `.portraitOnly` → returns `.portrait`.
      - `.trainingAllowLandscape` → returns existing `.allButUpsideDown` / `.landscape` / `.portrait` per `manualPreference`.
    - `setScope(_ newScope:)`: if `newScope == .allOrientations`, set `scope = .allOrientations`, `manualPreference = .automatic`, return `nil` (no forced snap-back); if transitioning to `.portraitOnly` from `.trainingAllowLandscape` (or `.allOrientations`), return `.portrait`.
    - `requestManualToggle`: works in both `.trainingAllowLandscape` and `.allOrientations`, toggling between `.forcedLandscape` and `.forcedPortrait`; leaving training calls `clearManualOverride()` (`resetManualPreference()`) to restore `.all` gravity rotation without snapping orientation.
  - `AppOrientationController.uiInterfaceOrientationMask(for:)`: add `if options.contains(.portraitUpsideDown) { mask.insert(.portraitUpsideDown) }`, guaranteeing `KlineTrainerAppDelegate.application(_:supportedInterfaceOrientationsFor:)` returns the active mask across all 4 orientations on iPad.
  - `AppOrientationController.currentDeviceFamily`: `.padOrDesktop` on Catalyst or `UIDevice.current.userInterfaceIdiom == .pad`, else `.phone`.
  - `AppOrientationController.currentLandscapeIslandEdge()`: returns `.none` immediately when `currentDeviceFamily == .padOrDesktop` (defense-in-depth alongside `chartHorizontalInsets` checking `isCompactLandscape == false`).
- **`AppRootView.swift`**: passes `deviceFamily: AppOrientationController.currentDeviceFamily` into `AppOrientationPolicy.scope(...)` and calls `clearManualOverride()` when exiting training.

### 3.2 Responsive Non-Training Views & iOS 17.6-Safe Sheets (`1.2`)
- **Pure Policy Module (`AdaptiveLayoutPolicy.swift`)**:
  - `HomeLayoutMode` (unified vertical structure across iPad portrait & landscape, aligned header + cards):
    - `width >= 960`: `.centeredSingleColumn(maxWidth: 840)` (iPad landscape proportionally widened).
    - `700 <= width < 960`: `.centeredSingleColumn(maxWidth: 700)` (iPad portrait).
    - `width < 700`: `.compactSingleColumn`.
  - `AnalyticsLayoutMetrics`: `gridColumns(forWidth:)` returns `2` when `width >= 760`, else `1`; `maxContentWidth = 1160`.
  - `SettlementLayoutMode`:
    - `width >= 780`: `.twoColumn(spacing: 24)`.
    - `600 <= width < 780`: `.centeredSingleColumn(maxWidth: 640)`.
    - `width < 600`: `.compactSingleColumn`.
    - `confirmButtonMaxWidth(forWidth:)`: `420` when `width >= 600`, else `nil`.
  - `AdaptiveSheetKind` (`.settings`, `.cacheManagement`, `.periodQuick`, `.indicatorQuick`, `.settlement`) and `AdaptiveSheetSizing.preferredSize(for:windowSize:)`: ideal sizes `.settings` `(720, 760)`, `.cacheManagement` `(680, 700)`, `.periodQuick` `(600, 620)`, `.indicatorQuick` `(700, 680)`, `.settlement` `(760, 740)`, clamped to `min(ideal, windowSize * 0.90)`. `usesPresentationDetents(for:)` returns `true` only on `.phone` so iPad sheets open directly at full `preferredContentSize` instead of collapsing to `.medium`.
- **`SheetPreferredSizeBridge.swift`** (`#if canImport(UIKit)`, iOS 17.6 compatible — NO `.presentationSizing`):
  - Walks the responder chain (`parent` / `next` up to the nearest `UIViewController` whose `presentingViewController != nil`) and sets its `preferredContentSize` in `didMoveToWindow`, `viewWillAppear`, `viewDidAppear`, and `viewWillLayoutSubviews` when running on `.padOrDesktop` with a regular-width window (`>= 600pt`).
  - Wired at the `AppRootView.swift` sheet call site (keeping `SettlementView.swift` free of UIKit), `TrainingPeriodQuickSheet.swift`, and `TrainingIndicatorQuickSheet.swift`.

### 3.3 iPad Training Layout & Dynamic Sub-Chart Capacity (`1.3`)
- **`SubChartCapacityPolicy.swift`**:
  - Extend `maxVisibleSubCharts(paneMode:orientation:formFactor:panelHeight: CGFloat? = nil) -> Int`:
    - `.compactPhone`: 100% unchanged (`dual` → 2, `single` → 4).
    - `.largeTabletOrDesktop`: height-driven capacity spanning full `0..4`:
      - `panelHeight == nil` → `4`
      - `panelHeight >= 300` → `4`
      - `panelHeight >= 230` → `3`
      - `panelHeight >= 160` → `2`
      - `panelHeight >= 110` → `1`
      - `panelHeight < 110` → `0` (plus `RenderStateBuilder.make` already computes `min(config.subChartCount, max(0, capacityLimit))` and `ChartPanelFrames.split(in:subChartCount: 0)` allocates 100% height to the main K-line chart).
- **`TrainingLayoutMetrics.swift`**:
  - Add `isWideTopBar: Bool` and `isSpaciousBottomBar: Bool` to `TrainingLayoutConfiguration`.
  - `TrainingView.layoutConfig` (`TrainingView.swift:144`) passes `deviceFamily: AppOrientationController.currentDeviceFamily` into `TrainingLayoutConfiguration.resolve(...)`.
  - `resolve(containerSize:isRegularWidthAndHeight:deviceFamily: AppDeviceFamily = .phone)`:
    - Defaulting `deviceFamily = .phone` preserves full source compatibility with existing 2-argument phone tests in `TrainingLayoutMetricsTests`.
    - `.padOrDesktop`: `formFactor = .largeTabletOrDesktop`, `isCompactLandscape = false`, `showsManualRotationButton = true`, `dualPaneAxis = (containerSize.width > containerSize.height) ? .horizontal : .vertical`, `singlePanePeriodBarHeight = 36`, `isWideTopBar = containerSize.width >= 900`, `isSpaciousBottomBar = containerSize.width >= 560`.
    - `.phone`: preserves exact size-class expression `SubChartCapacityPolicy.formFactor(isRegularWidthAndHeight: isRegularWidthAndHeight)` and all existing rules unchanged.
  - Compact fallback (`< 560pt`): `!isWideTopBar && !isCompactLandscape` renders the compact vertical top/bottom bars without `TrainingCompactLandscapeTopBar`.
  - `DrawingStylePanelLayout`:
    - `resolvedLandscapeDockSide` & `shouldSuppressForLoupe` activate whenever `isCompactLandscape || dualPaneAxis == .horizontal` (so iPad landscape gets side-docking, auto-dodge, and loupe suppression while portrait retains top/bottom docking).
    - Add `horizontalSideDockedPanelWidth(containerWidth:paneMode:isCompactLandscape:)`: iPhone uses `compactLandscapePanelWidth`; iPad landscape uses target `360pt` clamped cleanly to `halfPane - 16pt` (min `260pt`).
- **`ChartContainerView.swift`**:
  - Compute `isPadOrDesktop = (AppOrientationController.currentDeviceFamily == .padOrDesktop)` and pass `formFactor = isPadOrDesktop ? .largeTabletOrDesktop : SubChartCapacityPolicy.formFactor(isRegularWidthAndHeight:)` plus `panelHeight: bounds.height`.
  - Preserve `view.window?.bounds.size` and `SubChartCapacityPolicy.orientation(boundsSize: referenceSize)` tokens inside `currentMaxVisibleSubCharts`.
  - Replace hardcoded `.compactPhone` in `syncPeriodSwipeProvider`'s preview snapshot provider with `self.currentMaxVisibleSubCharts(for: view.bounds, view: view, engine: engine)`.
- **Bars, Alerts, `TradeBoxView.swift`, `DrawingStylePanel.swift`**:
  - Top bar shows `↻ 横屏 / ↩ 竖屏`, keeps stock title readable, enlarges clock/indicator/pencil icons (`20pt`, `38×34`), and uses horizontal bordered `结束` / `退出` buttons on iPad; `wideTopBar` engages at `width >= 900` so portrait (e.g., 744pt iPad mini) uses 2-row `portraitTopBar` cleanly. End-training / end-review prompts use `.alert` with explicit Cancel (`否`/`取消`) + Destructive actions.
  - Bottom bars (`TradeActionBar`, `ReviewControlBar`, `PolylineDraftBottomBar`) preserve `.frame(height: BottomBarMetrics.height(isCompactLandscape: ...))` and `LandscapeSymmetricBottomBar` structure while adding `PadSymmetricBottomBar` & handedness-aligned `PolylineDraftBottomBar` (`LandscapeHandednessToggleButton`, period + price adjacent on one side, grouped larger action buttons on the preferred hand side).
  - `TradeBoxView` caps card width (`maxWidth: 440`) when non-compact inside wide panels.
  - `DrawingStylePanel` adds `isHorizontalSideDocked: Bool` (`⇄` toggle & horizontal param arrangement) without violating any `DrawingStylePanelSourceGuardTests` rule (zero `.padding(`, intact `.contentShape` / `.onTapGesture` / `.accessibilityIdentifier`, intact `DrawingTypeOverlay` call sites).

### 3.4 Apple Pencil Full Support (`1.4`)
- **Pure Policy Module (`ChartPencilGesturePolicy.swift`)**:
  - `ChartTouchKind`: `.direct`, `.pencil`.
  - `singleTouchAllowedKinds = [.direct, .pencil]` (pan, vertical period swipe, tap, long-press crosshair, drawing anchor & node drag).
  - `multiTouchAllowedKinds = [.direct]` (two-finger pan & pinch stay finger-only).
  - `longPressAllowableMovement: CGFloat = 18` (cross-device `UILongPressGestureRecognizer` tolerance: accommodates Pencil tip micro-jitter while keeping finger long-press crisp and responsive).
  - `shouldBeginScribbleOnCanvas: Bool = false`.
- **`ChartGestureArbiter.swift`**: configures `allowedTouchTypes` & `longPress.allowableMovement` inside `attach(to:)`, leaving `handleSinglePan` untouched.
- **`KLineView.swift`**:
  - Adds `UIScribbleInteraction(delegate: self)` returning `false` from `scribbleInteraction(_:shouldBeginAt:)` so Pencil dragging never invokes iPadOS Scribble on the K-line canvas while keeping `DrawingTextInputBar` text input Scribble-capable.
  - Accepts `.direct` and `.pencil` single touches in `touchesBegan(_:with:)`.

### 3.5 External Hardware Keyboard Shortcuts (`1.5`)
- **Pure Policy Module (`TrainingKeyboardShortcutPolicy.swift`)**:
  - Keys: `.space`, `.upArrow`, `.downArrow`, `.characterB`, `.characterS`, `.escape`, `.digit1`, `.digit2`.
  - Truth-table guards (evaluated in strict order):
    1. Disallowed modifiers (`.command`, `.control`, `.option`) → `nil`.
    2. `hasBlockingModalOrAlert == true` → `nil` (deterministic suppression covering all 14 blocking alerts/sheets/popovers in `TrainingView` plus root modal state: `confirmingEnd`, `confirmingDeleteDrawing`, `confirmingDeletePolylineNode`, `finalizeFailed`, `replaySettlementFailed`, `backFailed`, `exitInFlight`, `cannotPreserveOnExit`, `discardFailedFrom != nil`, `confirmingEndReview`, `reviewFailedAction != nil`, `drawingSettingsPresented`, `showsIndicatorSheet`, `showsPeriodSheet`, AND `isRootModalActive: Bool = false` passed from `AppRootView` as `router.activeModal != nil`). Bridge also calls `resignFirstResponder()` whenever `isSuppressed` flips `true`.
    3. `isTextInputActive == true` → `nil` (blocks all shortcuts during `DrawingTextInputBar` editing or `TradeBoxView` `qtyFocused` typing or any live `UITextInput` first responder).
    4. `.escape`: dismiss open `TradeBoxView` > exit crosshair > exit drawing mode (`nil` if none active, including while quick sheets are open since guard 2 already suppressed `Esc` when `hasBlockingModalOrAlert == true`).
    5. `isTradeBoxOpen == true` → `nil` for all other keys (`Space`, `↑`, `↓`, `B`, `S`, `1`, `2`).
    6. `.space` → `mode == .review ? .stepReviewForward : .holdOrObserve` (gated by `canAdvance = engine.flow.canAdvance()`).
    7. `.upArrow` → `.switchPeriod(.toLarger)`; `.downArrow` → `.switchPeriod(.toSmaller)`.
    8. `.characterB` → `canBuySell && canBuy ? .openTradeBox(.buy) : nil`; `.characterS` → `canBuySell && canSell ? .openTradeBox(.sell) : nil` (where `canBuySell` binds to `engine.flow.canBuySell()`, `canBuy` binds to `engine.buyEnabled`, and `canSell` binds to `engine.sellEnabled` — no hardcoded `mode != .review`).
    9. `.digit1` / `.digit2` → `paneMode == .dual ? .selectActivePanel(.upper/.lower) : nil`.
- **UIKit Bridge (`TrainingKeyboardShortcutBridge.swift`)** (`#if canImport(UIKit)`, iOS 17.6 compatible):
  - `TrainingKeyboardShortcutHostController: UIViewController` backed by a `ResponderHostView` (`override var canBecomeFirstResponder: Bool { !isTextInputActive && !isSuppressed }`).
  - Registers `UIKeyCommand`s for Space, Up/Down arrows, `b`, `s`, Escape, `1`, `2` with `wantsPriorityOverSystemBehavior = true`.
  - **First-responder acquisition & re-acquisition**:
    - Claims `becomeFirstResponder()` in `viewDidAppear`.
    - Re-acquires via `DispatchQueue.main.async` in `updateUIViewController` whenever suppression/text-input transitions from blocked → unblocked (after `TradeBoxView` closes or `qtyFocused` becomes `false`, after sheets/alerts dismiss, or when exiting drawing text input), provided the key window's current first responder is NOT a `UITextInput`/`UITextField`/`UITextView`.
    - Calls `resignFirstResponder()` when `isSuppressed` flips `true` and in `dismantleUIViewController`.
- **Wiring (`TradeBoxView.swift`, `TrainingView.swift`)**:
  - `TradeBoxView` accepts optional `onQtyFocusChanged: ((Bool) -> Void)? = nil`, emitting `qtyFocused` changes and `false` on `onDisappear`.
  - `TrainingView` attaches `.background(TrainingKeyboardShortcutBridge(...))` outside `DrawingStylePanelSourceGuardTests`'s sliced block.

---

## 4. Verification & Split View Acceptance Matrix
1. **Host SwiftPM tests**: `swift test --package-path ios/Contracts` (covering orientation policy, layout policies across **Slide Over `320pt`**, **1/3 Split View**, **1/2 Split View**, **2/3 Split View**, **iPad mini 7 `744×1133` & `1133×744`**, **iPad Pro 10.5/12.9 portrait & landscape**, `0..4` sub-chart height capacities, Pencil touch/tolerance/Scribble policy, keyboard shortcut truth table, and all source guards).
2. **Mac Catalyst tests + zero-warning gate**: `xcodebuild test` + `.github/scripts/catalyst-gate.sh` (including UIKit gesture/Scribble verification).
3. **iOS & concrete iPad Simulator builds**: `generic/platform=iOS Simulator` + installed iPad simulator target build.
4. **Independent L2 Spec, Plan, and Pre-PR reviews** via `review-routing` + 4 green GitHub CI checks on the PR.
