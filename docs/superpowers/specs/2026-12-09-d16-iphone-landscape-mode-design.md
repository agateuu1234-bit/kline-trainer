# D1.6 Design Specification — iPhone 训练页横屏模式（全屏单屏 & 左右双屏看盘）

**Date**: 2026-12-09  
**Baseline**: `origin/main` (`0ce55d1d`, post-D1.5 #274 + B2.6 #275 + B2.6-1 #276 + #277)  
**Target Branch**: `feat/d16-iphone-landscape-mode`  
**Status**: Revised after L2 Spec Review R1

---

## 1. Scope & Non-Goals

### 1.1 In Scope
1. **Page-scoped interface orientation control** on iPhone:
   - Training page (`Normal`, `Replay`, `Review`) supports both portrait and landscape (`Portrait`, `LandscapeLeft`, `LandscapeRight`).
   - Home, Analytics, History sheet, Settings sheet, and Settlement sheet stay strictly locked to `Portrait` (including exiting training or presenting Settlement over `activeTraining != nil`, which must immediately snap back to portrait).
   - **Dual rotation trigger**:
     - Auto-rotation when iOS Portrait Orientation Lock is off: rotating the phone sideways enters landscape and rotating upright returns to portrait.
     - Manual one-tap toggle (`↻ 横屏` / `↩ 竖屏`) in the training top bar: always visible on compact iPhone (`formFactor == .compactPhone`). When iOS Portrait Orientation Lock is ON, it is the sole trigger to rotate into landscape and back to portrait; when Portrait Orientation Lock is OFF, tapping it acts as an explicit orientation override (sticky until the user taps the toggle again or leaves the training scope / opens a modal).
2. **Compact single-row landscape top bar (35pt)** and **Dynamic Island / Home Indicator safe-area discipline** for 852×393 (and SE-class 667×375 through Pro Max 932×430).
3. **Unified dual-pane ↔ single-pane full-screen layout in landscape**:
   - Landscape dual-pane (`HStack`, 50% / 50% + 1pt vertical divider): `.upper` maps to **left pane**, `.lower` maps to **right pane** (naturally left-small / right-large under default small-to-large order); fused per-pane top bar (`period pill + legend + ⤢`), no horizontal period bar, red active-pane border + bottom segmented toggle + vertical single-finger swipe switching paired periods.
   - Landscape single-pane (unified for single-pane-at-launch and zooming via `⤢`): full-width canvas, compact 25pt horizontal period bar (`SinglePanePeriodBar`) + `⤡` return-to-dual button + vertical single-finger period swipe coexisting, **no** red active-pane border.
   - Seamless inheritance of pane mode, active panel, selected periods, zoom scale, and pan offset across portrait ↔ landscape rotations.
4. **Scheme A ultra-slim bottom bar (`BottomBarMetrics.height == 43pt`)** across `TradeActionBar`, `DrawingBottomBar`, `PolylineDraftBottomBar`, and `ReviewControlBar`, plus compact landscape `TradeBoxView` preserving `tradeStripStillValid` & `TradeConfirmGuard`.
5. **Sub-chart capacity & inherited D1.5 / B2.6 features**:
   - `maxVisibleSubCharts == 2` in iPhone landscape (both single-pane and dual-pane), restoring 0~4 in portrait single-pane.
   - Full preservation of right/left edge bounce, 1pt wicks/dojis, uniform-width volume/indicator bars, crosshair sliding into sub-charts, tap-to-cycle synced across panels/indicators, and landscape-adapted quick sheets (`⏱` / `📈`).
6. **Landscape drawing shield & loupe adaptation**:
   - Deterministic shield convergence across `VStack` ↔ `HStack` rotation (`DrawingShieldGeometry`, `.onGeometryChange` on both panels, `.task(id: dualPaneAxis)`).
   - Horizontal dual-pane edge-tap guard (`DrawingEdgeTapPolicy` returns `nil` for `forwardedLowerPanelTopPoint` in `.horizontal` mode and splits top-bar slop into left/right halves).
   - Horizontal dual-pane opposite-side loupe (`DrawingLoupeLayout.loupeFrame(..., dualAxis:)`: dragging left anchors loupe in right pane; dragging right anchors loupe in left pane) and landscape single-pane safe-corner loupe (`singlePaneLoupeFrame` capped width to avoid finger occlusion and safe-area overflow).
   - Horizontal dual-pane vertical period conveyor (`PeriodSwipeTransitionLayout` + `PeriodSwipeTransitionController` + `PeriodConveyorHostView`: rigid side-by-side 2-column vertical slide and boundary bounce).
7. **D2 Reusability**: Platform-independent `DualPaneLayoutAxis` and `TrainingLayoutConfiguration` abstractions reusable for iPad (`largeTabletOrDesktop`).

### 1.2 Non-Goals
- Do **not** implement iPad pages or enable iPad landscape (`INFOPLIST_KEY_UISupportedInterfaceOrientations_iPad` stays `"UIInterfaceOrientationPortrait"`).
- Do **not** touch `backend/`, `CONTRACT_VERSION`, frozen contracts (`docs/governance/m01-*`, `m04-*`, `m05-*`), or commit untracked mockup files.
- Do **not** reintroduce any legacy standalone "single-pane mode" (`sessionLayoutMode` / `showsReturnToDual` remain retired).

---

## 2. Architecture & Design

### 2.1 Orientation State Machine & App Delegate (`§1.1`)

#### Pure Policy & State (`AppOrientationController.swift`)
Placed in `KlineTrainerContracts/App/AppOrientationController.swift` with pure value types outside `#if canImport(UIKit)` so host `swift test` covers every branch:

- `OrientationMaskOptions: OptionSet, Equatable, Sendable`:
  - `.portrait` (bit 0), `.landscapeLeft` (bit 1), `.landscapeRight` (bit 2), `.landscape = [.landscapeLeft, .landscapeRight]`, `.allButUpsideDown = [.portrait, .landscape]`.
- `AppOrientationScope: Equatable, Sendable`:
  - `.portraitOnly`
  - `.trainingAllowLandscape`
- `AppOrientationLockPreference: Equatable, Sendable`:
  - `.automatic`
  - `.forcedPortrait`
  - `.forcedLandscape`
- `AppOrientationPolicy`:
  - `static func scope(isTrainingActive: Bool, isAnalyticsPresented: Bool, hasActiveModal: Bool) -> AppOrientationScope`
  - Returns `.trainingAllowLandscape` **if and only if** `isTrainingActive && !isAnalyticsPresented && !hasActiveModal`; otherwise `.portraitOnly`.
  - Rationale: `AppRouter.sessionEnded` / `presentReplaySettlement` (`AppRouter.swift`) set `activeModal = .settlement` while keeping `activeTraining != nil` until settlement confirmation (`AppRootView.swift` `sheetContent`). Requiring `!hasActiveModal` guarantees Settlement, Settings, History, Analytics, and Home are all `.portraitOnly` immediately upon presentation.
- `AppOrientationState: Equatable, Sendable`:
  - `scope: AppOrientationScope = .portraitOnly`
  - `manualPreference: AppOrientationLockPreference = .automatic`
  - `supportedOrientations: OrientationMaskOptions`:
    - When `scope == .portraitOnly`: `.portrait`
    - When `scope == .trainingAllowLandscape`:
      - `.automatic` → `.allButUpsideDown`
      - `.forcedPortrait` → `.portrait`
      - `.forcedLandscape` → `.landscape`
  - `mutating func setScope(_ newScope: AppOrientationScope) -> OrientationMaskOptions?`:
    - When transitioning into `.portraitOnly`, resets `manualPreference = .automatic` and returns `.portrait` (triggering immediate snap-back via `requestGeometryUpdate`).
    - When already `.portraitOnly`, returns `nil`.
    - When transitioning into `.trainingAllowLandscape`, resets `manualPreference = .automatic` and returns `nil` (allowing natural physical orientation if system Portrait Lock is off, or staying portrait until `↻ 横屏` is tapped if Portrait Lock is on).
  - `mutating func requestManualToggle(isCurrentlyLandscape: Bool) -> OrientationMaskOptions?`:
    - Guard `scope == .trainingAllowLandscape`, else returns `nil` (fail-closed outside training).
    - If `isCurrentlyLandscape`: sets `manualPreference = .forcedPortrait`, returns `.portrait`.
    - If `!isCurrentlyLandscape`: sets `manualPreference = .forcedLandscape`, returns `.landscapeRight`.
  - **Design invariant — why `.forcedLandscape` uses `.landscape` mask and does NOT auto-relax on `UIDevice.orientationDidChangeNotification`**: iOS provides no public API to detect whether Control Center Portrait Orientation Lock is enabled. If `.forcedLandscape` automatically relaxed back to `.allButUpsideDown` on device orientation notifications, iOS Portrait Orientation Lock would snap the user back into portrait while holding the phone sideways or dismissing a quick sheet. Keeping `.forcedLandscape` with `.landscape` mask allows both `landscapeLeft` and `landscapeRight` (so rotating 180° to swap Dynamic Island side works naturally) while keeping `↩ 竖屏` as the explicit return control.

#### UIKit / AppKit Integration
- **`KlineTrainer.xcodeproj/project.pbxproj`**: Update both Debug and Release `INFOPLIST_KEY_UISupportedInterfaceOrientations_iPhone` to `"UIInterfaceOrientationPortrait UIInterfaceOrientationLandscapeLeft UIInterfaceOrientationLandscapeRight"`. Leave `INFOPLIST_KEY_UISupportedInterfaceOrientations_iPad = "UIInterfaceOrientationPortrait"` untouched.
- **`KlineTrainerApp.swift`**: Under `#if canImport(UIKit) && !targetEnvironment(macCatalyst)`, define `KlineTrainerAppDelegate: NSObject, UIApplicationDelegate` returning `AppOrientationController.shared.supportedInterfaceOrientations` from `application(_:supportedInterfaceOrientationsFor:)`, and attach `@UIApplicationDelegateAdaptor(KlineTrainerAppDelegate.self) private var appDelegate`.
- **`AppOrientationController` (`@MainActor @Observable`)**:
  - `apply(scope:)` updates `state.setScope(scope)`; if scope changed or a target geometry mask is returned, invokes `syncSystemOrientation(requestedGeometry:)`.
  - `toggleManualOrientation(isCurrentlyLandscape:)` updates `state.requestManualToggle(isCurrentlyLandscape:)`, and invokes `syncSystemOrientation(requestedGeometry:)`.
  - Inside `#if canImport(UIKit) && !targetEnvironment(macCatalyst)`: iterates connected `UIWindowScene`s, updates `rootViewController` (and any `presentedViewController` chain) via `setNeedsUpdateOfSupportedInterfaceOrientations()`, and if `requestedGeometry != nil`, calls `scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in }`.
  - Under `#else` (macOS SwiftPM host & Mac Catalyst): pure state updates only, zero warnings or runtime calls.
- **`AppRootView.swift`**: Computes `desiredOrientationScope = AppOrientationPolicy.scope(isTrainingActive: router.activeTraining != nil, isAnalyticsPresented: router.isAnalyticsPresented, hasActiveModal: router.activeModal != nil)`. Observes ALL three signals via `.onAppear` and `.onChange(of: desiredOrientationScope)` (which recomputes whenever `router.activeTraining != nil`, `router.isAnalyticsPresented`, or `router.activeModal?.id` changes) and calls `AppOrientationController.shared.apply(scope: desiredOrientationScope)`.

---

### 2.2 Layout Configuration & Sub-Chart Capacity (`§1.2`, `§1.3`, `§1.4`, `§2`)

#### `TrainingLayoutMetrics.swift`
Pure platform-independent types (zero `#if canImport(UIKit)` dependencies):
- `DualPaneLayoutAxis: Equatable, Sendable { case vertical, horizontal }`
- `TrainingTopBarMetrics`: `compactLandscapeHeight: CGFloat = 35`
- `TrainingLayoutConfiguration: Equatable, Sendable`:
  - `static let sharedBottomBarHeight: CGFloat = 43` (literal matching `BottomBarMetrics.height` in `UI/BottomBarMetrics.swift`, verified equal by a Catalyst unit test so `TrainingLayoutMetrics.swift` remains platform-independent).
  - `orientation: SubChartCapacityPolicy.ScreenOrientation`
  - `formFactor: SubChartCapacityPolicy.ScreenFormFactor`
  - `dualPaneAxis: DualPaneLayoutAxis`
  - `isCompactLandscape: Bool`
  - `usesCompactSingleRowTopBar: Bool`
  - `topBarHeight: CGFloat?` (`35` in compact landscape, `nil` in portrait)
  - `singlePanePeriodBarHeight: CGFloat` (`25` in compact landscape, `30` in portrait)
  - `bottomBarHeight: CGFloat` (`43`)
  - `showsManualRotationButton: Bool` (`formFactor == .compactPhone`)
  - `dualPaneDividerThickness: CGFloat` (`1.0`)
  - `func maxVisibleSubCharts(paneMode: PaneDisplayMode) -> Int` → delegates directly to `SubChartCapacityPolicy.maxVisibleSubCharts(paneMode:orientation:formFactor:)`.
  - `static func resolve(containerSize: CGSize, isRegularWidthAndHeight: Bool) -> TrainingLayoutConfiguration`:
    - Uses `SubChartCapacityPolicy.formFactor(isRegularWidthAndHeight:)` and `SubChartCapacityPolicy.orientation(boundsSize:)`.
    - On iPhone 16 Pro Max landscape (`932×430`), UIKit reports `horizontalSizeClass == .regular` and `verticalSizeClass == .compact`, so `isRegularWidthAndHeight` (`horizontal == .regular && vertical == .regular`) is `false` → `.compactPhone` + `.landscape` → `isCompactLandscape = true`, `dualPaneAxis = .horizontal`.
    - On zero/degenerate `containerSize`, `SubChartCapacityPolicy.orientation(boundsSize:)` returns `.portrait`, so initial layout defaults safely to portrait until real bounds arrive.

#### Window-Aware `SubChartCapacityPolicy` Lookup in `ChartContainerView.swift`
In landscape dual-pane (`HStack`), on smaller iPhones (e.g. 667×375 minus safe areas), each panel's individual `bounds` can be nearly square or slightly taller than wide (~274×297). Using `let referenceSize = (view.window?.bounds.size).flatMap { ($0.width > 0 && $0.height > 0) ? $0 : nil } ?? bounds.size` guarantees `SubChartCapacityPolicy` evaluates `.landscape` consistently across both panes (`maxVisibleSubCharts == 2`), while portrait single-pane resolves `.portrait` + `.single` (`4`) and Mac Catalyst / iPad resolves `.largeTabletOrDesktop` (`4`).

---

### 2.3 Top Bar, Dual/Single Panes, Bottom Bars & Sheets (`§1.2`, `§1.3`, `§1.4`)

1. **Top Bar (`TrainingView.swift`)**:
   - **Portrait**: Existing 2-row top bar preserved; adds a compact `↻ 横屏` button (`accessibilityIdentifier("trainingOrientationToggleButton")`) next to `返回` when `layoutConfig.showsManualRotationButton` is true.
   - **Landscape (`usesCompactSingleRowTopBar == true`)**: Single horizontal row of fixed height `35pt` (`TrainingTopBarMetrics.compactLandscapeHeight`), structured to fit comfortably even at SE-class `667pt` width (verified by a hosted width-fitting test at `667×375` and `852×393`):
     - **Leading**: `返回` + `bar.stockNameDisplay` (`lineLimit(1)`, `minimumScaleFactor(0.75)`) + `↩ 竖屏` button (`accessibilityIdentifier("trainingOrientationToggleButton")`).
     - **Center**: Single-line compact 5-metric strip (`总资金`, `成本/股`, `股数`, `仓位`, `本局盈亏`) using `TrainingTopBarContent` formatting and `profitRed`/`lossGreen` colors, with compact horizontal spacing and `minimumScaleFactor(0.7)`.
     - **Trailing**: When `!isDrawingActive`: `⏱` (`trainingPeriodButton`), `📈` (`trainingIndicatorButton`), `✏️` (if `showsDrawingShell`), `结束` (red tint, separated from `✏️`). When `isDrawingActive`: `退出` (exits drawing mode).
   - **Safe Area**: Top bar controls sit strictly inside safe area insets (respecting left/right Dynamic Island).

2. **Chart Panels (`ChartPanelsContainer` in `TrainingView.swift`)**:
   - `case .dual`:
     - `.vertical`: existing `VStack(spacing: 0)` with `upperPanel()`, horizontal `Divider()`, `lowerPanel()`.
     - `.horizontal`: `HStack(spacing: 0)` with `upperPanel()` (50%), 1pt vertical separator (`Rectangle().fill(Color(uiColor: .separator)).frame(width: 1)`), `lowerPanel()` (50%). Both panels use `.frame(maxWidth: .infinity, maxHeight: .infinity)`.
     - Active red border (`TrainingPanelHighlight.shouldShowRedBorder`) renders only in `.dual` mode on `activePanel`.
   - `case .single(let visiblePanel)`:
     - `SinglePanePeriodBar` adds `var barHeight: CGFloat = SinglePanePeriodBarMetrics.height` (default `30` keeps all portrait callers and `SinglePanePeriodBarMetrics.height == 30` invariant untouched). Landscape passes `SinglePanePeriodBarMetrics.compactLandscapeHeight` (`25pt`).
     - Vertical single-finger swipe coexists with chip taps and `⤡`; no red border is rendered.

3. **Bottom Bars & `TradeBoxView`**:
   - All 4 bottom bars (`TradeActionBar`, `DrawingBottomBar`, `PolylineDraftBottomBar`, `ReviewControlBar`) keep `.frame(height: BottomBarMetrics.height)` (`43pt`).
   - `.background(.bar, ignoresSafeAreaEdges: [.bottom, .horizontal])` extends bar chrome under Home Indicator and horizontal safe-area edges while keeping buttons inside safe areas.
   - `TradeActionBar` / `ReviewControlBar`: `[左周期 | 右周期]` segmented picker in `.dual`, single-period pill in `.single`.
   - `TradeBoxView(isCompactLandscape: Bool = false)`: when `true`, renders a compact 3-row floating card (~110pt tall) anchored at the bottom of the active panel, preserving `normalize`, `live.effectiveShares`, `TradeConfirmGuard.apply`, and `tradeStripStillValid`.

4. **Quick Sheets & Drawing Overlays**:
   - `TrainingPeriodQuickSheet` & `TrainingIndicatorQuickSheet`: `@Environment(\.verticalSizeClass)` switches `.presentationDetents` to `verticalSizeClass == .compact ? [.large] : [.medium, .large]` so landscape sheets open full height and scroll cleanly without clipping toolbar buttons.
   - `DrawingStylePanel`, `DrawingTypeOverlay`, `DrawingStyleParams`, `DrawingTextStyleParams`, `DrawingSettingsPopover`: accept `var isCompactLandscape: Bool = false`.
     - **Position semantics in horizontal dual-pane**: `stylePanelPosition` (`.top` / `.bottom`) docks the compact style panel to the top or bottom of the chart container (`ChartPanelsContainer`), and `⇅` toggles `.top` ↔ `.bottom` so users can move the panel clear of whichever vertical region they are drawing in. `DrawingShieldGeometry` intersects the panel frame against both left (`upperFrame`) and right (`lowerFrame`) panes automatically.
     - Landscape layout: single-row horizontally scrollable `DrawingTypeOverlay` (`11` tools + `⇅`), compact 2-column 3-row `DrawingStyleParams`, compact `DrawingTextStyleParams`, and vertically scrollable `DrawingSettingsPopover` (`maxHeight: 240`).

---

### 2.4 Landscape Shields, Edge Taps, Loupe & Period Conveyor (`§1.3`, `§1.5`)

1. **Shields & Rotation Convergence (`ChartPanelsContainer`, `DrawingShieldGeometry`)**:
   - Add `.onGeometryChange(for: CGRect.self) { $0.frame(in: .named("chart")) }` on both `upperPanel()` and `lowerPanel()` alongside existing `PreferenceKey` reporting, plus `.task(id: dualPaneAxis)` in `ChartPanelsContainer` and `syncPanelShields()` on `layoutConfig.isCompactLandscape` changes in `TrainingView`.

2. **Edge-Tap Policy (`DrawingEdgeTapPolicy.swift`)**:
   - `forwardedLowerPanelTopPoint(from:point:bounds:mainChartFrame:dualAxis:)` defaults `dualAxis = .vertical` and returns `nil` when `dualAxis == .horizontal` (no vertical cross-pane anchor leakage in left/right split).
   - `forwardedTopBarTapTarget(fromTopBarLocation:barWidth:dualAxis:dividerThickness:)`:
     - `.vertical`: `(.upper, CGPoint(x: location.x, y: 0))`
     - `.horizontal`: left half (`x < panelWidth`) → `(.upper, CGPoint(x: x, y: 0))`; right half (`x >= panelWidth + dividerThickness`) → `(.lower, CGPoint(x: x - panelWidth - dividerThickness, y: 0))`; divider hairline (`[panelWidth, panelWidth + dividerThickness)`) → `nil`.

3. **Loupe Geometry (`DrawingLoupeGeometry.swift`, `DrawingLoupeGeometry+SinglePane.swift`, `DrawingLoupeView.swift`)**:
   - **Plumbing path**: `TrainingView` → `ChartPanelsContainer(dualPaneAxis:)` → `DrawingLoupeHostView(dualAxis:)` → `DrawingLoupeHostView.Coordinator.dualAxis` → `DrawingLoupeLayout.loupeFrame(sourcePanel:upperFrame:lowerFrame:dualAxis:)`. `topSafeInset` for `singlePaneLoupeFrame` continues to come from `max(24, view.renderState.indicatorLegend?.mainSafeBandHeight ?? 24)` in `ChartContainerView` (legend-band height inside the panel below `SinglePanePeriodBar`).
   - **Dual-Pane Horizontal (`dualAxis == .horizontal`)**:
     - `.upper` (left) → `targetFrame = lowerFrame` (right); `.lower` (right) → `targetFrame = upperFrame` (left).
     - `width = targetFrame.width - horizontalInset * 2`
     - `availableHeight = targetFrame.height - topInset - bottomInset`
     - `height = min(floor(targetFrame.height * 0.62), availableHeight)`
     - `x = targetFrame.minX + horizontalInset`
     - `y = targetFrame.minY + topInset + floor((availableHeight - height) * 0.5)`
     - Fail-closed to `.zero` on non-finite or non-positive dimensions.
   - **Single-Pane Landscape (`singlePaneLoupeFrame`)**:
     - When `panelFrame.width > panelFrame.height`: `loupeWidth = min(max(150, floor(panelFrame.width * 0.40)), min(300, maxWidth))`. On a `734pt` wide landscape canvas, `loupeWidth == 293pt`, leaving `≈ 429pt` horizontal clearance (`734 - 293 - 12`) on the opposite side so it never collides with the dragging finger even inside the `20pt` hysteresis deadband.
     - Portrait (`panelFrame.width <= panelFrame.height`) keeps the exact existing formula unchanged.

4. **Horizontal Dual-Pane Period Conveyor (`PeriodSwipeTransitionLayout.swift`, `PeriodSwipeTransitionController.swift`)**:
   - **Pure types (`PeriodSwipeTransitionLayout.swift`)**:
     - `PeriodConveyorColumnSlotFrame: Equatable, Sendable { role: PeriodConveyorSlotRole; frame: CGRect }`
     - `PeriodConveyorHorizontalDualStripSpec: Equatable, Sendable { slots: [PeriodConveyorColumnSlotFrame]; dividerFrame: CGRect; containerSize: CGSize; startOriginY: CGFloat; slideDeltaY: CGFloat; duration: TimeInterval }`
     - `PeriodConveyorHorizontalDualBounceSpec: Equatable, Sendable { slots: [PeriodConveyorColumnSlotFrame]; dividerFrame: CGRect; containerSize: CGSize; bounceDeltaY: CGFloat; duration: TimeInterval }`
     - **Explicit rigid 2-column vertical slide**:
       - On `.up`: left column stacks `.exitingUpper` (`y: 0`) above `.newUpper` (`y: panelHeight`); right column stacks `.exitingLower` (`y: 0`) above `.newLower` (`y: panelHeight`); full-height vertical divider (`x: leftWidth, y: 0, width: dividerWidth, height: 2 * panelHeight`). `startOriginY = 0`, `slideDeltaY = -panelHeight`.
       - On `.down`: left column stacks `.newUpper` (`y: 0`) above `.exitingUpper` (`y: panelHeight`); right column stacks `.newLower` (`y: 0`) above `.exitingLower` (`y: panelHeight`); full-height vertical divider. `startOriginY = -panelHeight`, `slideDeltaY = +panelHeight`.
     - **Boundary bounce**: `.currentUpper` (left, `x: 0, y: 0`) + vertical divider + `.currentLower` (right, `x: leftWidth + dividerWidth, y: 0`), `bounceDeltaY = boundaryBounceDistance(swipe:velocityY:containerHeight: panelHeight)`.
   - **Controller & Host View (`PeriodSwipeTransitionController.swift`)**:
     - `PeriodSwipeTransitionController` adds `@ObservationIgnored var dualPaneAxis: DualPaneLayoutAxis = .vertical` (synced from `ChartPanelsContainer`), captures both `.upper` & `.lower` exiting snapshots before switching when `paneMode == .dual && dualPaneAxis == .horizontal`, builds the horizontal dual spec using `resolvedDividerWidth()`, and invokes `hostView?.playHorizontalDual(spec:images:token:onComplete:)` / `hostView?.playHorizontalDualBoundaryBounce(spec:images:token:onComplete:)`.
     - `PeriodConveyorHostView` adds `buildHorizontalSlotContainer(frame:slots:dividerFrame:images:backgroundColor:isOpaque:)` (laying out each `UIImageView` at `slot.frame` and the vertical separator `UIView` at `dividerFrame`) and the two `playHorizontalDual*` methods reusing the exact same `CABasicAnimation("transform.translation.y")` / `CAKeyframeAnimation("transform.translation.y")` + `backdrop` mechanics.

---

## 3. Existing Invariants & Source-Guard Compatibility

All existing invariants remain strictly preserved:
- `TrainingViewShellSourceGuardTests`: exact `showsDrawingShell`, `showsActivePanelHighlight`, `stylePanelWillBeVisible`, `topBarDrawingEdgeOverlay` (sliced to `private static let metricRowH`), unconditional `onChange(of: engine.drawingSession.drawingModeActive)`, `.frame(height: BottomBarMetrics.height)` on all 4 bottom bars, absence of retired symbols (`sessionLayoutMode`, `showsReturnToDual`, `allowsVerticalPeriodSwipe`).
- `DrawingTapHitShieldTests`: `trainingContent` → `chartPanels` → `ChartPanelsContainer(` + `.overlay(alignment: stylePanelPosition == .top ? .top : .bottom)` + `.task(id: stylePanelPosition)` + `.task(id: stylePanelVisible)`.
- `DrawingStylePanelSourceGuardTests`: 5 group titles, semantic icon accessibility labels, no "不适用"/"N/A", `commit` body never reading `style`.
- `DrawingLoupeSinglePaneTests`: `SinglePanePeriodBarMetrics.height == 30`.
- Blind-test rule: top bar displays `TrainingTopBarContent.stockNameDisplay` (`"训练标的 · 盲测"` during Normal/Replay, real stock only in Review).

---

## 4. Verification Plan

1. `swift test --package-path ios/Contracts` (host unit tests for orientation policy/state machine, layout metrics, horizontal loupe & edge-tap geometry, horizontal period conveyor, and source guards).
2. `xcodebuild test -scheme KlineTrainerContracts-Package -destination 'platform=macOS,variant=Mac Catalyst' -only-testing:KlineTrainerContractsTests` + `.github/scripts/catalyst-gate.sh` (Catalyst UIKit tests including `DrawingBottomBarHeightTests`, `DrawingLayoutInvariantTests`, `DrawingTapHitShieldTests`, `PeriodSwipeTransitionUIKitTests`, landscape 667×375 & 852×393 compact top-bar width-fit test, landscape `ChartPanelsContainer` horizontal layout & shield convergence tests, and horizontal conveyor tests; zero `Sources/` warnings).
3. `xcodebuild build -project ios/KlineTrainer/KlineTrainer.xcodeproj -scheme KlineTrainer -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO` (verifies `KlineTrainerApp` delegate, `project.pbxproj` orientation keys, and full iOS app link).
4. Incremental Swift quality check and GitHub 4 required CI checks green on PR, plus non-programmer Chinese real-device acceptance checklist (including exit snap-back to portrait and Portrait Orientation Lock toggle).
