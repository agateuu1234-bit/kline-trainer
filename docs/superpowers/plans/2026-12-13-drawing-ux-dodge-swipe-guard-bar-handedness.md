# 画线交互三项体验升级 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use `superpowers:executing-plans` to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Deliver unified all-device/all-pane drawing style panel auto-dodge + loupe suppression (R1), drawing-mode anti-mis-touch vertical period swipe + unfinished draft confirmation guard (R2), and compact handedness-aligned drawing bottom bar + popover alignment (R3).

**Architecture:** Pure layout/gesture policy lives in `TrainingLayoutMetrics.swift` and `GestureClassifiers.swift` for fast macOS host unit testing, while `ChartGestureArbiter` consumes an injected `VerticalPeriodSwipePolicy` provider without touching `handleSinglePan`'s `drawingMode`-free invariant. Consumer-side draft protection (`DrawingEditRouter` + `TrainingEngine` read-only queries + `TrainingView` confirmation dialog) intercepts vertical swipes, single-pane chips, and keyboard shortcuts uniformly, and `DrawingBottomBar` shares `BottomBarMetrics.height(isCompactLandscape:)` and `@AppStorage("klineTrainer.landscapeHandedness")` across spacious/landscape layouts.

**Tech Stack:** Swift 6, SwiftUI, UIKit, Swift Testing, Mac Catalyst, iOS 17.6+ (`ios/Contracts` SwiftPM + `ios/KlineTrainer/KlineTrainer.xcodeproj`).

**Spec:** [2026-12-13-drawing-ux-dodge-swipe-guard-bar-handedness-design.md](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/ipad/docs/superpowers/specs/2026-12-13-drawing-ux-dodge-swipe-guard-bar-handedness-design.md)

---

## Global Constraints

- `IPHONEOS_DEPLOYMENT_TARGET = 17.6` (`ios/Contracts/Package.swift` `.iOS(.v17)`), zero unguarded iOS 18+ APIs (supports both 2017 iPad Pro on iPadOS 17.7 and iPad mini 7 on iPadOS 18+).
- Zero changes to `backend/`, `CONTRACT_VERSION.json`, `ios/Contracts/Package.resolved`; preserve blind-test anti-spoiler rules; never commit `.agc/` or `/tmp/*`.
- `ios/Contracts/Sources/` MUST have zero compiler warnings (enforced by `.github/scripts/catalyst-gate.sh` G4).
- Preserve D2a & PR #282 invariants: `.coordinateSpace(name: "chart")` shield convergence with zero ghost dead zones, dual/single loupe, iPad edge node drag, 11pt draft node tap radius + `shouldRecoverMicroSlipAsTap`, Apple Pencil 5 gestures, 4-bar equal height (`BottomBarMetrics.height(isCompactLandscape:)`), iPhone 390pt non-overflow.
- Preserve source guards: `DrawingGestureSourceGuardTests` (`GestureClassifiers.swift` & `ChartGestureArbiter.handleSinglePan..handleTwoFingerPan` & `TrainingEngine.restoreDrawingSessionAfterPeriodChange` / `switchPeriodCombo`), `TrainingViewShellSourceGuardTests` (`ChartContainerView.swift` forbids `allowsVerticalPeriodSwipe`), and `DrawingStylePanelSourceGuardTests.callSiteMeasuresBeforePadding`.

## Review Focus

1. **Single-pane portrait `.top` clearance vs shield dead zone**: If `singlePaneTopClearance` padding is placed before `DrawingShieldFrameKey.self` / `.onGeometryChange`, a transparent dead strip blocks chart taps below `SinglePanePeriodBar`; if omitted, the panel covers `SinglePanePeriodBar`. Pinned by Task 2 (`callSiteMeasuresBeforePadding` + Catalyst single-pane top-clearance & shield test).
2. **Drawing-mode Preset 5 (`interactiveDrag`) or 16pt flick stealing PR #282 18pt micro-slip tap recovery**: Under `.guarded` policy, `allowInteractiveVerticalDrag == false`, `allowMidStrokeTrigger == false`, and `allowShortFlick == false` must suppress `verticalDrag` / `periodSwipe` on `17pt / 500pt/s` so `maybeRecoverTapAfterSinglePan` still recovers rapid micro-slips as taps. Pinned by Task 3.
3. **Boundary swipe or 0-anchor undone polyline draft during draft protection**: Swiping past the first/last period must trigger normal boundary bounce without popping a draft confirmation dialog; an undone 0-anchor polyline draft (`isPolylineDraftActive == true && pendingAnchors.isEmpty`) must show Discard/Cancel without Finish; a `false` return from `finishPolylineDraft` must abort the period switch. Pinned by Task 4.
4. **120Hz touch-down / drag `.pending` stalls & stale shields after auto-dodge**: `onDrawingTouchPoint` must fire strictly post-commit (`defer` after tap commit & `.ended` node drag), and auto-dodge `.top <-> .bottom` in single-pane & dual-pane portrait must leave zero residual shield on the opposite side. Pinned by Task 2.
5. **Left-handed wide/landscape `DrawingBottomBar` height/overflow & popover anchoring**: Adding `LandscapeHandednessToggleButton` and removing the 720pt width cap in spacious/landscape mode must preserve exact `BottomBarMetrics.height(isCompactLandscape:)`, stay clean on iPhone 390pt/430pt portrait & narrow Split View, update `DrawingInteractionUISourceGuardTests` accurately, and anchor `DrawingSettingsPopover` to `.bottomLeading` when left-handed. Pinned by Task 5.

---

### Task 1: R1 Layout Policy & Unified Loupe Suppression (`TrainingLayoutMetrics.swift`)

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingLayoutMetrics.swift:262-296`
- Test: `ios/Contracts/Tests/KlineTrainerContractsTests/UI/TrainingLayoutMetricsTests.swift:382-537`

**Interfaces:**
- Consumes: `PanelId`, `PaneDisplayMode`, `DualPaneLayoutAxis`, `AppDeviceFamily`, `DrawingStylePanelPosition`.
- Produces:
  - `DrawingStylePanelLayout.autoDodgedVerticalPosition(touchYInPanel: CGFloat?, panelHeight: CGFloat, currentPosition: DrawingStylePanelPosition, hysteresis: CGFloat = 24) -> DrawingStylePanelPosition`
  - `DrawingStylePanelLayout.resolvedVerticalDockPosition(drawingModeActive: Bool, panel: PanelId, touchYInPanel: CGFloat, panelHeight: CGFloat, paneMode: PaneDisplayMode, dualPaneAxis: DualPaneLayoutAxis, currentPosition: DrawingStylePanelPosition, hysteresis: CGFloat = 24) -> DrawingStylePanelPosition`
  - Updated `DrawingStylePanelLayout.resolvedVerticalDualDockPosition(...)` (dual vertical dodge enabled for both `.phone` and `.padOrDesktop`)
  - Unified `DrawingStylePanelLayout.shouldSuppressForLoupe(...)` (`drawingModeActive && isLoupeActive` across all devices/orientations/panes)

- [ ] **Step 1: Write failing tests in `TrainingLayoutMetricsTests.swift`**

Update the historical iPhone/portrait assertions (`#405-411`, `#486-493`, `#528-535`) to reflect R1 + Q4-1, and add unified tests:

```swift
@Test("R1 unified vertical dodge covers iPhone & iPad portrait dual and single pane with 24pt hysteresis")
func unifiedVerticalAutoDodgeAndLoupeSuppression() {
    // Portrait dual pane: upper touch -> .bottom, lower touch -> .top on BOTH phone and pad
    for family in [AppDeviceFamily.phone, .padOrDesktop] {
        #expect(DrawingStylePanelLayout.resolvedVerticalDualDockPosition(
            deviceFamily: family, drawingModeActive: true, panel: .upper,
            paneMode: .dual, dualPaneAxis: .vertical, currentPosition: .top
        ) == .bottom)
        #expect(DrawingStylePanelLayout.resolvedVerticalDualDockPosition(
            deviceFamily: family, drawingModeActive: true, panel: .lower,
            paneMode: .dual, dualPaneAxis: .vertical, currentPosition: .bottom
        ) == .top)
        #expect(DrawingStylePanelLayout.resolvedVerticalDockPosition(
            drawingModeActive: true, panel: .lower, touchYInPanel: 100, panelHeight: 400,
            paneMode: .dual, dualPaneAxis: .vertical, currentPosition: .bottom
        ) == .top)
    }

    // Portrait single pane: midY = 300, hysteresis = 24
    #expect(DrawingStylePanelLayout.autoDodgedVerticalPosition(
        touchYInPanel: 325, panelHeight: 600, currentPosition: .bottom
    ) == .top)
    #expect(DrawingStylePanelLayout.autoDodgedVerticalPosition(
        touchYInPanel: 310, panelHeight: 600, currentPosition: .bottom
    ) == .bottom) // deadband retains
    #expect(DrawingStylePanelLayout.autoDodgedVerticalPosition(
        touchYInPanel: 275, panelHeight: 600, currentPosition: .top
    ) == .bottom)
    #expect(DrawingStylePanelLayout.autoDodgedVerticalPosition(
        touchYInPanel: .nan, panelHeight: 600, currentPosition: .top
    ) == .top)
    #expect(DrawingStylePanelLayout.resolvedVerticalDockPosition(
        drawingModeActive: true, panel: .upper, touchYInPanel: 450, panelHeight: 600,
        paneMode: .single(.upper), dualPaneAxis: .vertical, currentPosition: .bottom
    ) == .top)
    #expect(DrawingStylePanelLayout.resolvedVerticalDockPosition(
        drawingModeActive: false, panel: .upper, touchYInPanel: 450, panelHeight: 600,
        paneMode: .single(.upper), dualPaneAxis: .vertical, currentPosition: .bottom
    ) == .bottom)

    // Unified loupe suppression: active across phone & pad, portrait & landscape, dual & single
    for family in [AppDeviceFamily.phone, .padOrDesktop] {
        for axis in [DualPaneLayoutAxis.vertical, .horizontal] {
            for mode in [PaneDisplayMode.dual, .single(.upper)] {
                #expect(DrawingStylePanelLayout.shouldSuppressForLoupe(
                    isCompactLandscape: false, drawingModeActive: true, isLoupeActive: true,
                    paneMode: mode, dualPaneAxis: axis, deviceFamily: family
                ))
            }
        }
    }
}
```

- [ ] **Step 2: Run host test to verify it fails**

Run: `swift test --package-path ios/Contracts --filter TrainingLayoutMetricsTests`
Expected: FAIL (missing `autoDodgedVerticalPosition` / `resolvedVerticalDockPosition`, old assertions fail).

- [ ] **Step 3: Implement unified vertical auto-dodge and loupe suppression in `TrainingLayoutMetrics.swift`**

- Add `autoDodgedVerticalPosition` mirroring `autoDodgedDockSide` (`midY = panelHeight * 0.5`, finite/positive guards, `safeHysteresis`, `.bottom` flips to `.top` when `y > midY + safeHysteresis`, `.top` flips to `.bottom` when `y < midY - safeHysteresis`).
- Add `resolvedVerticalDockPosition` guarding `drawingModeActive && dualPaneAxis == .vertical`, switching `.dual` (`panel == .upper ? .bottom : .top`) vs `.single` (`autoDodgedVerticalPosition(...)`).
- Update `resolvedVerticalDualDockPosition` to remove the `deviceFamily == .padOrDesktop` restriction so `.dual` + `.vertical` applies on both `.phone` and `.padOrDesktop` (delegating to `resolvedVerticalDockPosition` logic or keeping `.dual` guard), and add a brief doc comment noting `deviceFamily` is retained for source compatibility.
- Simplify `shouldSuppressForLoupe` body to `drawingModeActive && isLoupeActive`, with a brief doc comment noting the trailing parameters (`paneMode`, `dualPaneAxis`, `deviceFamily`) are retained for source compatibility across callers.

- [ ] **Step 4: Run host test to verify it passes**

Run: `swift test --package-path ios/Contracts --filter TrainingLayoutMetricsTests`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingLayoutMetrics.swift ios/Contracts/Tests/KlineTrainerContractsTests/UI/TrainingLayoutMetricsTests.swift
git commit -m "feat(drawing-ux): unify vertical auto-dodge and loupe suppression in TrainingLayoutMetrics"
```

---

### Task 2: R1 `CGSize` Touch Propagation, Single-Pane Top Clearance & Shield Convergence

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/ChartContainerView.swift:27,36-41,50,59,81,120,193,211,734-751`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingView.swift:203-231,1205-1207,1545-1586`
- Test: `ios/Contracts/Tests/KlineTrainerContractsTests/Render/DrawingLoupeIntegrationTests.swift:920-955`
- Test: `ios/Contracts/Tests/KlineTrainerContractsTests/Render/DrawingTapHitShieldTests.swift`
- Test: `ios/Contracts/Tests/KlineTrainerContractsTests/Render/DrawingLayoutInvariantTests.swift`
- Test: `ios/Contracts/Tests/KlineTrainerContractsTests/Render/DrawingStylePanelSourceGuardTests.swift`

**Interfaces:**
- Consumes: Task 1 `DrawingStylePanelLayout.resolvedVerticalDockPosition` and `shouldSuppressForLoupe`.
- Produces: `ChartContainerView.onDrawingTouchPoint: ((PanelId, CGPoint, CGSize) -> Void)?`, `ChartPanelsContainer` single-pane `.top` clearance post-measurement.

- [ ] **Step 1: Write failing tests (integration + shield + layout invariant)**

1. In `DrawingLoupeIntegrationTests.swift`, extend `polylineSelectNodeDragSurvivesAutoDodgeOnTouchDown` (`:893`; existing 3-param closure `{ _, _, _ in }` at `:922-925` keeps arity): add explicit assertions verifying passed `panelSize == view.bounds.size`, plus a closure-computed vertical single-pane post-commit flip check (using the established closure-computation pattern in that test rig, while full `ChartPanelsContainer` shield convergence is verified in Step 1.2) confirming `.bottom` -> `.top` moves cleanly post-commit without touching `touchesBegan` or 120Hz `.changed`.
2. In `DrawingTapHitShieldTests.swift`, add `singlePanePortraitAutoDodgeAndTopClearanceShieldMatchesVisibleCard` testing `.single(.upper)` `.bottom` <-> `.top` with self-consistent test fixture `singlePanePeriodBarHeight: 36` (production uses `SinglePanePeriodBarMetrics.height` = 30 portrait / 24 compact):
   - `shield[0]` flips to `.rect` whose `minY >= 36 + 8` when docked `.top` (cleared `SinglePanePeriodBar`, zero extra top padding inside shield), and old bottom area taps become unshielded;
   - iPhone `.dual` `.vertical` flip `.bottom` <-> `.top` clears opposite pane to `.unshielded` (extending `DrawingTapHitShieldTests` alongside iPad dual coverage).
3. In `DrawingLayoutInvariantTests.swift`, verify `chartFrameIdenticalAcrossFourStates` with `singlePane: .upper` `.top` & `.bottom` matches non-drawing single-pane frame (no K-line compression).

- [ ] **Step 2: Run host + targeted Catalyst tests to verify failure**

Run host: `swift test --package-path ios/Contracts --filter "DrawingStylePanelSourceGuardTests|TrainingLayoutMetricsTests"`
Run Catalyst slice (from `ios/Contracts`):
`xcodebuild test -scheme KlineTrainerContracts-Package -destination 'platform=macOS,variant=Mac Catalyst' -only-testing:KlineTrainerContractsTests/DrawingLoupeIntegrationTests -only-testing:KlineTrainerContractsTests/DrawingTapHitShieldTests -only-testing:KlineTrainerContractsTests/DrawingLayoutInvariantTests`
Expected: FAIL (signature `((PanelId, CGPoint, CGSize) -> Void)?` / single-pane `.top` clearance not yet implemented).

- [ ] **Step 3: Implement `CGSize` touch callback, unified vertical dodge wiring & post-measurement top clearance**

1. In `ChartContainerView.swift`, change `onDrawingTouchPoint` type (struct property, `init`, `Coordinator` property & `init`) from `((PanelId, CGPoint, CGFloat) -> Void)?` to `((PanelId, CGPoint, CGSize) -> Void)?`. In `notifyDrawingTouchIfUnshielded(_:)`, guard `view.bounds.width > 0, view.bounds.height > 0` and call `onDrawingTouchPoint?(panel, point, view.bounds.size)`.
2. In `TrainingView.swift`:
   - Update `handleLandscapeDrawingTouch(panel:at:panelSize: CGSize)` and call site at `panel(_:)` to receive `panelSize`.
   - Pass `panelSize.width` to `resolvedLandscapeDockSide(...)`, and compute `nextPosition = DrawingStylePanelLayout.resolvedVerticalDockPosition(drawingModeActive: engine.drawingSession.drawingModeActive, panel: panel, touchYInPanel: point.y, panelHeight: panelSize.height, paneMode: engine.paneMode, dualPaneAxis: layoutConfig.dualPaneAxis, currentPosition: stylePanelPosition)` replacing `resolvedVerticalDualDockPosition`.
   - In `ChartPanelsContainer.stylePanelCard`, AFTER `.padding(.vertical, 8)` (strictly after `DrawingShieldFrameKey.self` & `.onGeometryChange(for: CGRect.self)` so `callSiteMeasuresBeforePadding` stays untouched and transparent inset never enters shield), compute `let singlePaneTopClearance: CGFloat = (!usesHorizontalSideDock && stylePanelPosition == .top && engine.paneMode != .dual) ? singlePanePeriodBarHeight : 0` and apply `.padding(.top, singlePaneTopClearance)`.

- [ ] **Step 4: Verify host source guards + incremental Mac Catalyst run for touched UIKit suites**

Run host: `swift test --package-path ios/Contracts --filter "DrawingStylePanelSourceGuardTests|TrainingLayoutMetricsTests"`
Run Catalyst slice (from `ios/Contracts`):
`xcodebuild test -scheme KlineTrainerContracts-Package -destination 'platform=macOS,variant=Mac Catalyst' -only-testing:KlineTrainerContractsTests/DrawingLoupeIntegrationTests -only-testing:KlineTrainerContractsTests/DrawingTapHitShieldTests -only-testing:KlineTrainerContractsTests/DrawingLayoutInvariantTests`
Expected: PASS across both host & Catalyst slices, zero `Sources/` warnings.

- [ ] **Step 5: Commit**

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/Render/ChartContainerView.swift ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingView.swift ios/Contracts/Tests/KlineTrainerContractsTests/Render/DrawingLoupeIntegrationTests.swift ios/Contracts/Tests/KlineTrainerContractsTests/Render/DrawingTapHitShieldTests.swift ios/Contracts/Tests/KlineTrainerContractsTests/Render/DrawingLayoutInvariantTests.swift
git commit -m "feat(drawing-ux): propagate panel size for unified auto-dodge and single-pane top clearance"
```

---

### Task 3: R2 Layer 1 — `VerticalPeriodSwipePolicy` & `ChartGestureArbiter` Policy Injection

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/ChartEngine/GestureClassifiers.swift:8-19,128-265`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/ChartEngine/ChartGestureArbiter.swift:34-43,207-220,340-375`
- Test: `ios/Contracts/Tests/KlineTrainerContractsTests/GestureClassifiersTests.swift:440-480`
- Test: `ios/Contracts/Tests/KlineTrainerContractsTests/ChartEngine/DrawingGestureSourceGuardTests.swift`
- Test: `ios/Contracts/Tests/KlineTrainerContractsTests/Render/DrawingLoupeIntegrationTests.swift`

**Interfaces:**
- Consumes: `SwipeDirection`, `GesturePhase`, `SinglePanStep`, `shouldCommitVerticalPeriodSwipe`.
- Produces:
  - `public struct VerticalPeriodSwipePolicy: Equatable, Sendable` (`.standard`, `.guarded`)
  - `shouldCommitVerticalPeriodSwipe(translation: CGPoint, velocityY: CGFloat, policy: VerticalPeriodSwipePolicy = .standard) -> Bool`
  - `singlePanStep(..., verticalSwipePolicy: VerticalPeriodSwipePolicy = .standard)`
  - `singlePanSupersede(..., enableInteractiveVerticalDrag: Bool = false)` (called with `interactiveEnabled && swipePolicy.allowInteractiveVerticalDrag`)
  - `ChartGestureArbiter.verticalPeriodSwipePolicyProvider: (() -> VerticalPeriodSwipePolicy)?`

- [ ] **Step 1: Write failing tests in `GestureClassifiersTests.swift` and UIKit arbiter tests**

In `GestureClassifiersTests.swift` (`DrawingModePanReleaseTests` or new `@Suite("R2 VerticalPeriodSwipePolicy")`), assert:
1. `.standard` preserves `36pt`, `16pt/420pt/s` flick, mid-stroke, and interactive drag.
2. `.guarded` (`minVerticalDistance == 72`, `verticalDominanceRatio == 1.8`, `allowShortFlick == false`, `allowMidStrokeTrigger == false`, `allowInteractiveVerticalDrag == false`):
   - `17pt / 500pt/s` flick -> `false` / `periodSwipe == nil`;
   - `56pt` vertical drag -> `periodSwipe == nil`;
   - `80pt` vertical with `50pt` horizontal (`80 <= 50 * 1.8 = 90`) -> `periodSwipe == nil`;
   - `80pt` vertical with `30pt` horizontal (`80 > 54` and `>= 72`) on `.ended` -> `periodSwipe == .up` / `.down`;
   - `.changed` with `enableMidStrokeVerticalSwipe: true` + `enableInteractiveVerticalDrag: true` under `.guarded` emits `periodSwipe == nil`, `verticalDrag == nil`;
   - Horizontal pan under `.guarded` still locks `.horizontalActive` and emits exact deltas unblocked;
   - Non-finite (`nan` / `infinity`) `translation` or `velocityY` returns `false`.
3. In `DrawingLoupeIntegrationTests.swift` (UIKit arbiter), verify `ChartGestureArbiter` with `verticalPeriodSwipePolicyProvider = { .guarded }`, `isInteractiveVerticalDragEnabled = { true }`, `isMidStrokeVerticalSwipeEnabled = { true }`:
   - 17pt fast vertical micro-slip (`velocityY = -450`) triggers ZERO `onVerticalSwipe`, ZERO `onVerticalDrag`, and still recovers tap via PR #282 `shouldRecoverMicroSlipAsTap`;
   - 85pt vertical swipe (`x: 10, y: -85`) emits `onVerticalSwipe(.up)` on `.ended` only;
   - Horizontal pan emits `onPan` deltas normally;
   - `supersedeSinglePanForMultitouch` emits zero `onVerticalDrag(.cancelled)` under `.guarded`.

- [ ] **Step 2: Run host test to verify it fails**

Run: `swift test --package-path ios/Contracts --filter "GestureClassifiersTests|DrawingGestureSourceGuardTests"`
Expected: FAIL (`VerticalPeriodSwipePolicy` undefined).

- [ ] **Step 3: Implement `VerticalPeriodSwipePolicy` & arbiter injection**

1. In `GestureClassifiers.swift` (zero `drawingTakesOver` / `DrawingModePanPolicy` / `panPolicyInDrawingMode` tokens!):
   - Define `VerticalPeriodSwipePolicy` with `.standard` (`36, 0, true, true, true`) and `.guarded` (`72, 1.8, false, false, false`).
   - Add `shouldCommitVerticalPeriodSwipe(translation: CGPoint, velocityY: CGFloat, policy: VerticalPeriodSwipePolicy = .standard) -> Bool` (checks finite inputs, dominance ratio `abs(translation.y) > abs(translation.x) * policy.verticalDominanceRatio` when ratio > 0, `abs(translation.y) >= policy.minVerticalDistance`, and `policy.allowShortFlick` fallback). Forward existing 2-param `shouldCommitVerticalPeriodSwipe(translationY:velocityY:)` to `.standard`.
   - Extend `singlePanStep` with defaulted `verticalSwipePolicy: VerticalPeriodSwipePolicy = .standard`, gating `enableInteractiveVerticalDrag` and `enableMidStrokeVerticalSwipe` and `.ended` commit.
2. In `ChartGestureArbiter.swift`:
   - Add `public var verticalPeriodSwipePolicyProvider: (() -> VerticalPeriodSwipePolicy)?` (outside `handleSinglePan..handleTwoFingerPan`).
   - Inside `handleSinglePanForTesting` and `supersedeSinglePanForMultitouch`, resolve `let swipePolicy = verticalPeriodSwipePolicyProvider?() ?? .standard`, gate `interactiveEnabled` & pass `verticalSwipePolicy: swipePolicy` with ZERO `drawingMode` references inside `handleSinglePan`.

- [ ] **Step 4: Run host + UIKit arbiter tests**

Run: `swift test --package-path ios/Contracts --filter "GestureClassifiersTests|SinglePanRouteTests|DrawingGestureSourceGuardTests"`
Run Catalyst slice: `xcodebuild test -scheme KlineTrainerContracts-Package -destination 'platform=macOS,variant=Mac Catalyst' -only-testing:KlineTrainerContractsTests/DrawingLoupeIntegrationTests`
Expected: PASS, `noTakeoverPathInClassifiers` & `singlePanHandlerIsDrawingAgnostic` strictly green.

- [ ] **Step 5: Commit**

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/ChartEngine/GestureClassifiers.swift ios/Contracts/Sources/KlineTrainerContracts/ChartEngine/ChartGestureArbiter.swift ios/Contracts/Tests/KlineTrainerContractsTests/GestureClassifiersTests.swift ios/Contracts/Tests/KlineTrainerContractsTests/Render/DrawingLoupeIntegrationTests.swift
git commit -m "feat(drawing-ux): add VerticalPeriodSwipePolicy.guarded for drawing-mode swipe anti-mis-touch"
```

---

### Task 4: R2 Layer 2 — Unfinished Draft Guard & Confirmation Dialog

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingEditRouter.swift:935-1005`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingEngine.swift:560-575,864-875`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/ChartContainerView.swift:27,50,59,120,193,211,264-279` (note: Task 2 already rewrote these initializers/helpers with `CGSize`; Task 4 also wires `onRequestPeriodSwitch` in `init` body & `Coordinator.sync` assignments)
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingView.swift:100-130,273-285,405-425,494-505,1160-1166,1200-1210,1257-1306`
- Test: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingEditRouterTests.swift`
- Test: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/PolylineDraftRouterTests.swift`
- Test: `ios/Contracts/Tests/KlineTrainerContractsTests/TrainingEnginePeriodPaneTests.swift`
- Test: `ios/Contracts/Tests/KlineTrainerContractsTests/Render/DrawingLoupeIntegrationTests.swift`
- Test: `ios/Contracts/Tests/KlineTrainerContractsTests/Render/TrainingViewShellSourceGuardTests.swift`

**Interfaces:**
- Consumes: Task 3 `ChartGestureArbiter.verticalPeriodSwipePolicyProvider`.
- Produces:
  - `DrawingEditRouter.hasUnfinishedDraft(engine: TrainingEngine) -> Bool`
  - `DrawingEditRouter.canFinishUnfinishedDraftForPeriodSwitch(engine: TrainingEngine) -> Bool`
  - `TrainingEngine.canSwitchPeriodCombo(direction: PeriodDirection) -> Bool` (`previewPanelStatesAfterStep(direction) != nil`)
  - `TrainingEngine.canSelectSinglePanePeriod(_ target: Period) -> Bool`
  - `ChartContainerView.onRequestPeriodSwitch: ((PeriodDirection, SwipeDirection?, CGFloat) -> Bool)?`
  - `TrainingView` `PendingDraftPeriodSwitch`, `requestPeriodSwitchIfNeeded`, `confirmationDialog("当前有未完成的划线草稿", ...)`

- [ ] **Step 1: Write failing host + Catalyst tests**

1. Host tests (`PolylineDraftRouterTests.swift` / `DrawingEditRouterTests.swift` / `TrainingEnginePeriodPaneTests.swift`):
   - `hasUnfinishedDraft`: `false` when not in drawing mode or in `.select` with empty pending; `true` when polyline draft active with 0 anchors (after `undoPendingAnchor` to 0), 1 anchor, 2+ anchors; `true` when `.trendLine` / `.goldenRatio` has 1 pending anchor (`!pendingAnchors.isEmpty`); `false` once finished/cancelled.
   - `canFinishUnfinishedDraftForPeriodSwitch`: `true` only when polyline draft with `>= 2` anchors and not node-dragging; `false` for 0/1-anchor polyline draft and 1-anchor `.trendLine`.
   - `canSwitchPeriodCombo`: `false` at period boundaries (top/bottom of `sessionPeriodOrder`), `true` when valid step exists; `canSelectSinglePanePeriod`: `false` when same period / `.dual` / unavailable period, `true` for valid other period.
2. Catalyst integration tests (`DrawingLoupeIntegrationTests.swift`):
   - Coordinator wires `arbiter.verticalPeriodSwipePolicyProvider` to return `.guarded` when drawing mode active and `.standard` when inactive.
   - With `onRequestPeriodSwitch` intercepting when `hasUnfinishedDraft == true`, triggering vertical swipe `.up` returns intercepted, preserves `pendingAnchors`, triggers no period change, then replaying Discard / Finish+Switch executes cleanly.

- [ ] **Step 2: Run host tests to verify failure**

Run: `swift test --package-path ios/Contracts --filter "PolylineDraftRouterTests|DrawingEditRouterTests|TrainingEnginePeriodPaneTests|DrawingGestureSourceGuardTests"`
Expected: FAIL (`hasUnfinishedDraft` / `canSwitchPeriodCombo` / `canSelectSinglePanePeriod` undefined).

- [ ] **Step 3: Implement draft predicates, read-only period boundary queries, and consumer dialog flow**

1. `DrawingEditRouter.swift`: add `hasUnfinishedDraft(engine:)` and `canFinishUnfinishedDraftForPeriodSwitch(engine:)` (`canFinishPolylineDraft(engine:)`).
2. `TrainingEngine.swift`:
   - Add `canSwitchPeriodCombo(direction: PeriodDirection) -> Bool` returning `previewPanelStatesAfterStep(direction) != nil` (keeps `switchPeriodCombo` D31 slice untouched).
   - Add `canSelectSinglePanePeriod(_ target: Period) -> Bool` verifying `.single(let visiblePanel)`, `availableSessionPeriodOrder.contains(target)`, `!(allCandles[target] ?? []).isEmpty`, and `resolvedSinglePanePair(visiblePanel: visiblePanel, target: target) != nil`.
3. `ChartContainerView.swift`:
   - Add `onRequestPeriodSwitch: ((PeriodDirection, SwipeDirection?, CGFloat) -> Bool)?` on `ChartContainerView` & `Coordinator`.
   - In `Coordinator.attach(to:)`: set `arbiter.verticalPeriodSwipePolicyProvider` returning `self.isDrawing(engine: engine) ? .guarded : .standard`.
   - In `arbiter.onVerticalSwipe`: resolve `dir = periodDirection(for: swipe)` & `velocityY = self.arbiter.lastVerticalSwipeVelocityY`; if `self.onRequestPeriodSwitch?(dir, swipe, velocityY) == true`, return early without switching. (Verify ZERO `allowsVerticalPeriodSwipe` token anywhere in `ChartContainerView.swift`.)
4. `TrainingView.swift`:
   - Add `private enum PendingDraftPeriodSwitch` (`.combo(direction: PeriodDirection, swipe: SwipeDirection?, velocityY: CGFloat)` | `.singlePane(Period)`) and `@State private var pendingDraftPeriodSwitch: PendingDraftPeriodSwitch? = nil`.
   - Implement `requestPeriodSwitchIfNeeded(_ target: PendingDraftPeriodSwitch) -> Bool` (returns `true` if intercepted; returning `false` means the **caller proceeds with its original direct/animated path**) and `executePeriodSwitch(_ target: PendingDraftPeriodSwitch)` (for `.combo(direction:swipe:velocityY:)`, branches on `if let swipe` to replay `periodSwipeController.performAnimatedSwitch(swipe:engine:velocityY:)` vs direct `engine.switchPeriodCombo(direction:)`; for `.singlePane(let period)`, executes `tradeStrip = nil; drawingSettingsPresented = false; crosshairOwner = nil; engine.selectSinglePanePeriod(period); lifecycle.autosave(immediate: true)`), and wire all 3 paths:
     - `ChartContainerView` `onRequestPeriodSwitch`
     - `handleKeyboardShortcutAction` (`.switchPeriod`)
     - `ChartPanelsContainer` `onSelectSinglePanePeriod`
   - Clear `pendingDraftPeriodSwitch = nil` in `toggleDrawing()`, `drawingModeActive` `onChange` (wait: remember `TrainingViewShellSourceGuardTests.drawingModeOnChangeStaysUnconditional` asserts `!ocBody.contains("if ")`, so plain assignment `pendingDraftPeriodSwitch = nil` with NO `if` satisfies both `tradeBoundary` and `drawingModeOnChangeStaysUnconditional`!), and `.onDisappear`; include `pendingDraftPeriodSwitch != nil` in `hasBlockingKeyboardModal` (note: while the confirmation dialog is open, keyboard shortcuts stay locked while chart taps remain live; a subsequent vertical swipe re-enters `requestPeriodSwitchIfNeeded` and cleanly replaces `pendingDraftPeriodSwitch`).
   - Attach `.confirmationDialog("当前有未完成的划线草稿", isPresented: ..., titleVisibility: .visible)` with conditional `"完成并切换"` (`if DrawingEditRouter.canFinishUnfinishedDraftForPeriodSwitch(engine: engine)` -> finish then execute only if `true`), `"放弃草稿并切换"` (`.destructive` -> execute), and `"取消"` (`.cancel` -> clear).
    - Scope note (Spec Review M4): `onReturnToDual` (`returnToDualPane` / `applyReconciledPeriodPaneState`) intentionally remains on existing dual-pane reconciliation outside the 3 period-switch paths decided in Q2.

- [ ] **Step 4: Run host + Catalyst tests**

Run: `swift test --package-path ios/Contracts --filter "PolylineDraftRouterTests|DrawingEditRouterTests|TrainingEnginePeriodPaneTests|DrawingGestureSourceGuardTests|TrainingViewShellSourceGuardTests"`
Run Catalyst slice: `xcodebuild test -scheme KlineTrainerContracts-Package -destination 'platform=macOS,variant=Mac Catalyst' -only-testing:KlineTrainerContractsTests/DrawingLoupeIntegrationTests -only-testing:KlineTrainerContractsTests/TrainingViewShellSourceGuardTests`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingEditRouter.swift ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingEngine.swift ios/Contracts/Sources/KlineTrainerContracts/Render/ChartContainerView.swift ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingView.swift ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/PolylineDraftRouterTests.swift ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingEditRouterTests.swift ios/Contracts/Tests/KlineTrainerContractsTests/TrainingEnginePeriodPaneTests.swift ios/Contracts/Tests/KlineTrainerContractsTests/Render/DrawingLoupeIntegrationTests.swift
git commit -m "feat(drawing-ux): intercept period switching with confirmation dialog when drawing draft is active"
```

---

### Task 5: R3 — `DrawingBottomBar` Compact Handedness Cluster & `DrawingSettingsPopover` Anchor

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/DrawingModeBar.swift:7-127`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/DrawingSettingsPopover.swift:7-55`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingView.swift:682-749,805-821`
- Test: `ios/Contracts/Tests/KlineTrainerContractsTests/Render/DrawingInteractionUISourceGuardTests.swift:107-191`
- Test: `ios/Contracts/Tests/KlineTrainerContractsTests/Render/DrawingBottomBarHeightTests.swift`
- Test: `ios/Contracts/Tests/KlineTrainerContractsTests/Render/TrainingViewShellSourceGuardTests.swift`

**Interfaces:**
- Consumes: `LandscapeHandedness`, `LandscapeHandednessToggleButton`, `@AppStorage("klineTrainer.landscapeHandedness")`.
- Produces:
  - `DrawingBottomBar(..., landscapeHandedness: LandscapeHandedness = .rightHanded, onToggleLandscapeHandedness: (() -> Void)? = nil, ...)`
  - `DrawingSettingsPopover(..., anchorLeading: Bool = false)`.

- [ ] **Step 1: Write failing tests (source guards + Catalyst bottom bar & popover layout tests)**

1. Update `DrawingInteractionUISourceGuardTests.bottomBarHasExactlyFiveKeys` (`DrawingModeBar.swift` `DrawingBottomBar` slice):
   - Expect `bar.components(separatedBy: "Button").count - 1 == 9` (the 7 literal `Button`s inside `coreActions` + 1 literal `Button` inside `settingsKey` + 1 `LandscapeHandednessToggleButton(` inside `handednessToggleView`; naming `coreActions`, `settingsKey`, and `compactCluster` without `"Button"` keeps substring count exact while reusing all controls cleanly across both layout branches);
   - Expect `bar.contains("LandscapeHandednessToggleButton(")`, `bar.contains("usesHandednessCluster")`, and verify both `coreActions` and `compactCluster` contain NO `Spacer(`.
2. In `DrawingBottomBarHeightTests.swift`, add Catalyst rendering tests:
   - Widths `390` (portrait), `430` (portrait), `560` (iPad 1/2 Split View, `isSpaciousWidth: true`), `734` (iPhone compact landscape), `1024` / `1133` (iPad landscape, `isSpaciousWidth: true`), with both `showsHideKey: false` and `showsHideKey: true`, `.rightHanded` and `.leftHanded`:
     - Exact height matches `BottomBarMetrics.height(isCompactLandscape:)` within `0.5pt`;
     - Rendered width `<= targetWidth` (zero overflow/truncation);
     - Compact cluster on spacious/landscape places core keys tightly grouped without full-bar spread, and mirrors X-ordering when toggled between `.rightHanded` (toggle left, controls right) and `.leftHanded` (controls left, toggle right).
   - Popover alignment test (`DrawingSettingsPopover`, covering Spec Review S1): verify card frame sits near leading edge (`minX <= 24`) when `anchorLeading: true` and near trailing edge (`maxX >= width - 24`) when `anchorLeading: false`.

- [ ] **Step 2: Run host source-guard test to verify it fails**

Run: `swift test --package-path ios/Contracts --filter "DrawingInteractionUISourceGuardTests|TrainingViewShellSourceGuardTests"`
Expected: FAIL on missing `LandscapeHandednessToggleButton(` / `usesHandednessCluster` in `DrawingBottomBar`.

- [ ] **Step 3: Implement `DrawingBottomBar` compact handedness cluster & `DrawingSettingsPopover` alignment**

1. `DrawingModeBar.swift` (`DrawingBottomBar`):
   - Add `var landscapeHandedness: LandscapeHandedness = .rightHanded`, `var onToggleLandscapeHandedness: (() -> Void)? = nil`, and `private var usesHandednessCluster: Bool { isCompactLandscape || isSpaciousWidth }`.
   - Extract reusable helpers (all helper names intentionally omit `"Button"`):
     - `@ViewBuilder private var coreActions: some View`: `类型`, `🔒`, `🗑`, `↩`, `↪`, conditional `showsHideKey` `Menu` (7 literal `Button`s, no `Spacer()`).
     - `@ViewBuilder private var settingsKey: some View`: `⚙` button (1 literal `Button`).
     - `@ViewBuilder private var compactCluster: some View`: `HStack(spacing: showsHideKey ? 4 : 6) { coreActions; settingsKey }` (tightly grouped, zero internal `Spacer()`).
   - Add `handednessToggleView` rendering `LandscapeHandednessToggleButton(handedness: landscapeHandedness, onToggle: onToggleLandscapeHandedness)` when non-nil.
   - Branch `body`:
     - If `usesHandednessCluster`: `HStack(spacing: 8)` with `.rightHanded` -> `handednessToggleView`, `Spacer(minLength: 12)`, `compactCluster` vs `.leftHanded` -> `compactCluster`, `Spacer(minLength: 12)`, `handednessToggleView`, `.frame(maxWidth: .infinity)` (mirroring `PolylineDraftBottomBar`).
     - Else: exact compact layout `HStack(spacing: showsHideKey ? 4 : 6) { coreActions; Spacer(minLength: showsHideKey ? 0 : 4); settingsKey }`, `.frame(maxWidth: .infinity)`.
   - Keep `.buttonStyle(.bordered)`, `.controlSize(.regular)`, `.font(.system(size: 14).weight(.semibold))`, horizontal/vertical paddings, `.frame(height: BottomBarMetrics.height(isCompactLandscape: isCompactLandscape))`, bottom safe inset, and `.background(.bar, ignoresSafeAreaEdges: [.bottom, .horizontal])`.
2. `DrawingSettingsPopover.swift`:
   - Add `var anchorLeading: Bool = false`; switch `ZStack(alignment:)`, `.padding(.leading / .trailing, 12)`, and outer `.frame(..., alignment:)` cleanly based on `anchorLeading`.
3. `TrainingView.swift`:
   - Pass `landscapeHandedness: landscapeHandedness` and `onToggleLandscapeHandedness: { landscapeHandednessRaw = landscapeHandedness.toggled.rawValue }` to `DrawingBottomBar`.
   - Pass `anchorLeading: (layoutConfig.isCompactLandscape || layoutConfig.isSpaciousBottomBar) && landscapeHandedness == .leftHanded` to `DrawingSettingsPopover`.

- [ ] **Step 4: Run host + Catalyst bottom bar & shell tests**

Run: `swift test --package-path ios/Contracts --filter "DrawingInteractionUISourceGuardTests|TrainingViewShellSourceGuardTests"`
Run Catalyst slice: `xcodebuild test -scheme KlineTrainerContracts-Package -destination 'platform=macOS,variant=Mac Catalyst' -only-testing:KlineTrainerContractsTests/DrawingBottomBarHeightTests`
Expected: PASS, zero compiler warnings.

- [ ] **Step 5: Commit**

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/UI/DrawingModeBar.swift ios/Contracts/Sources/KlineTrainerContracts/UI/DrawingSettingsPopover.swift ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingView.swift ios/Contracts/Tests/KlineTrainerContractsTests/Render/DrawingInteractionUISourceGuardTests.swift ios/Contracts/Tests/KlineTrainerContractsTests/Render/DrawingBottomBarHeightTests.swift
git commit -m "feat(drawing-ux): group spacious DrawingBottomBar controls with handedness toggle"
```

---

### Task 6: Full Verification, Catalyst Gate Sync, Engineering Quality Check, Independent Pre-PR Review & PR

**Files:**
- Potentially update (only if new Catalyst tests alter counts): `.github/scripts/catalyst-uikit-baseline.txt`, `.github/scripts/catalyst-total-baseline.txt`, `.github/scripts/fixtures/*`

- [ ] **Step 1: Host full test suite**

Run: `swift test --package-path ios/Contracts`
Expected: 100% PASS, 0 failures.

- [ ] **Step 2: Sync Catalyst baselines/fixtures (if test count changed) & run full Mac Catalyst gate**

1. Sync `.github/scripts/catalyst-uikit-baseline.txt` (`python3 .github/scripts/uikit-expected-tests.py > .github/scripts/catalyst-uikit-baseline.txt`), inspect diff against `origin/main` (must only add new tests, zero accidental removals).
2. From `ios/Contracts`, run full Mac Catalyst test suite:
   `set -o pipefail && xcodebuild test -scheme KlineTrainerContracts-Package -destination 'platform=macOS,variant=Mac Catalyst' -only-testing:KlineTrainerContractsTests -derivedDataPath /tmp/derived -resultBundlePath /tmp/catalyst.xcresult 2>&1 | tee /tmp/catalyst-build.log`
3. Update `.github/scripts/catalyst-total-baseline.txt` (and `catalyst-gate.test.sh` fixtures if required by `.github/scripts/catalyst-gate.test.sh` drift checks).
4. Run `bash .github/scripts/catalyst-gate.test.sh` and `bash .github/scripts/catalyst-gate.sh /tmp/catalyst-build.log`.
Expected: `GATE PASS`, 0 warnings in `ios/Contracts/Sources/`, both scripts exit 0. Clean `/tmp/catalyst-build.log`, `/tmp/derived`, `/tmp/catalyst.xcresult`.

- [ ] **Step 3: iOS Simulator & iPad Simulator app builds**

1. Discover installed iPad simulator (`xcrun simctl list devices available`).
2. Run:
   - `xcodebuild build -project ios/KlineTrainer/KlineTrainer.xcodeproj -scheme KlineTrainer -destination 'generic/platform=iOS Simulator' -derivedDataPath /tmp/app-derived CODE_SIGNING_ALLOWED=NO`
   - `xcodebuild build -project ios/KlineTrainer/KlineTrainer.xcodeproj -scheme KlineTrainer -destination 'platform=iOS Simulator,name=<installed-iPad>' -derivedDataPath /tmp/ipad-app-derived CODE_SIGNING_ALLOWED=NO`
Expected: `** BUILD SUCCEEDED **`, 0 errors. Clean `/tmp/app-derived`, `/tmp/ipad-app-derived`.

- [ ] **Step 4: Changed-scope check & boundary audit**

Verify `git diff --name-only origin/main...HEAD` has ZERO modifications in `backend/`, `CONTRACT_VERSION.json`, `ios/Contracts/Package.resolved`, or `IPHONEOS_DEPLOYMENT_TARGET`, and confirm `.agc/` is untracked. Check `engineering-quality` criteria (no duplicated logic, shallow nesting, clean invariants).

- [ ] **Step 5: Independent Pre-PR Review (per `review-routing`)**

Run L2 (escalate to L3 only if risk signals warrant) via OMP against full `origin/main...HEAD` diff and fresh verification logs; fix any valid blockers and re-verify before final commit. Record full `review-routing` §5 ledger + `FINAL_SHA`.

- [ ] **Step 6: Push branch, open PR & verify GitHub required CI checks**

1. If baseline/fixtures were synced in Step 2, commit them cleanly before Pre-PR final check / push.
2. `git push -u origin feat/drawing-ux-dodge-swipe-guard-bar-handedness`
3. Open PR with `gh pr create` including Pre-PR Review Ledger, `FINAL_SHA`, verified local checks, and a concise Chinese real-device retest checklist.
4. Monitor `gh pr checks --watch` until all required checks pass.

---

### Plan Review Ledger (`review-routing` §5)
```text
Review: Plan Review / docs/superpowers/plans/2026-12-13-drawing-ux-dodge-swipe-guard-bar-handedness.md
Tier: L2 (Deep)
Reviewer requested: omp / opencode-go / glm-5.3 / high
Runtime observed: R1 provider=opencode-go, model=glm-5.3, stopReason=stop, tools=[read:59, grep:20, glob:3]; R2 tools=[read:32, grep:12, glob:1]; R3 tools=[read:19, grep:10, glob:1]
Reason: W3 Plan Review gate covering TDD completeness, source guards, 120Hz dodge timing, gesture arbitration, draft guard, and handedness bar
Outcome: PASS (after R1 Blocker 1 rename coreActionButtons -> coreActions, R2 B-NEW-1 split coreActions + settingsKey + compactCluster, and R1/R2 minor clarifications)
Rounds: 3 / 3 / 6
Failed invocations: 0
Fallback / escalation: none
Budget extensions: none
Unresolved blockers: none
```
- **Non-blocking R3 guidance notes for Task 5 execution**:
  - Use existing `closureBody(after:in:)` helper in `DrawingInteractionUISourceGuardTests.swift` to verify `coreActions` and `compactCluster` bodies omit `Spacer(`.
  - Update the assertion message/comment at `DrawingInteractionUISourceGuardTests.swift:116-117` alongside changing `== 8` to `== 9`.
