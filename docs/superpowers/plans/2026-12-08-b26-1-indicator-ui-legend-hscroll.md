# B2.6.1 Implementation Plan: Indicator Sidebar Widening + Sub-Chart Notice Refinement + Constant Single-Row Horizontal-Scrolling Main Legend + Wenhua-Style Vertical Period Swipe Transition

**Spec:** [2026-12-08-b26-1-indicator-ui-legend-hscroll-design.md](docs/superpowers/specs/2026-12-08-b26-1-indicator-ui-legend-hscroll-design.md)

```text
Review: Plan docs/superpowers/plans/2026-12-08-b26-1-indicator-ui-legend-hscroll.md
Tier: L2
Reviewer requested: omp / opencode-go / glm-5.3 / high (fallback to openai-codex/gpt-6.2-sol medium then kimi-code/k3.1-pro high during quota/time exploration, final PASS on opencode-go/glm-5.3 high)
Runtime observed: opencode-go/glm-5.3, stopReason=stop, tools=[read, grep, glob], EXIT_CODE=0
Reason: Multi-task TDD plan spanning UI width/copy guards, pure legend math + gesture intent arbitration, UIKit clipped rendering, SwiftUI/UIKit conveyor swipe animation, and Catalyst baseline sync
Outcome: PASS (resolved production non-nil PeriodSwipeTransitionController wiring, DynamicChartGeometryTests host timing, IndicatorLegendData real fields, and baseline regeneration commands; 0 remaining Critical/Major findings)
Rounds: 3 / 3 / 6
Failed invocations: 3 (glm-5.3 max-time 240 abort; gpt-6.2-sol usage_limit_reached; k3.1-pro max-time 300/450 abort whose thinking log surfaced exact plan fixes)
Fallback / escalation: codex usage_limit_reached -> kimi-code/k3.1-pro -> opencode-go/glm-5.3 spot-check PASS
Budget extensions: none
Unresolved blockers: none
```

## Global Constraints
- **Branch / Base:** Work strictly on `feat/b26-1-indicator-ui-legend-hscroll` branched off `origin/main` at `323afb58069286f58c60cee504d1d40e08a2c070` (B2.6 PR #275). Never commit directly to `main`.
- **Frozen Boundaries:** Do NOT touch backend files, `CONTRACT_VERSION`, or frozen Wave 0 governance docs (`docs/governance/m01-*`, `m04-*`, `m05-*`).
- **Compiler & UI Guardrails:**
  - Keep `ios/Contracts/Sources/` at **0 compiler warnings** (`catalyst-gate.sh` G4).
  - Keep every file in `SettingsChartIndicatorsSourceGuardTests.indicatorUIFilePaths` **< 500 lines** and compliant with Swift 6.1.2 `Binding(get:set:)` capture guards.
  - Preserve `PublicGestureSurfaceTests.swift` public API compatibility (compiles without `@testable`).
  - Preserve `DrawingGestureSourceGuardTests.swift` (no `drawingMode` or `panPolicyInDrawingMode` inside `handleSinglePan` / `singlePanStep`; D31 no-op guard before `.periodComboSwitched`), `TrainingViewShellSourceGuardTests.swift`, and pixel-identical `DrawingLayoutInvariantTests.swift`.
  - Keep macOS host `swift test --package-path ios/Contracts` building cleanly (wrap UIKit/SwiftUI-specific controller and UIKit test files cleanly inside `#if canImport(UIKit)`).

---

## Task 1: §1.1 Sidebar Widening + §1.2 Sub-Chart Notice Copy (TDD)

**Files:**
- Modify (test first): `ios/Contracts/Tests/KlineTrainerContractsTests/UI/SettingsChartIndicatorsSourceGuardTests.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsChartIndicatorsView.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/ChartIndicatorsSubSlotSection.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsChartIndicatorsDetailView.swift`

**Steps:**
1. **RED — Update source-guard assertions first:**
   - In `SettingsChartIndicatorsSourceGuardTests.swift`:
     - Replace width checks `"176"` → `"188"` and `"84"` → `"128"`.
     - Update detail-view and sub-slot notice assertions to `"第 3、4 副图仅在竖屏单图放大时显示"`.
     - Add negative assertions ensuring `!detailRaw.contains("及大屏")` and `!subSlotRaw.contains("及大屏")`.
   - Run `swift test --package-path ios/Contracts --filter SettingsChartIndicatorsSourceGuardTests` and confirm expected RED failure.
2. **GREEN — Apply minimal UI edits:**
   - `SettingsChartIndicatorsView.swift`:
     - Update header doc comment `176pt` / `84pt` → `188pt` / `128pt`.
     - Update `let leftWidth: CGFloat = isWide ? 188 : 128`.
     - Tighten row spacing/insets per Spec §2.1: `listRowInsets(EdgeInsets(top: 1, leading: isWide ? 6 : 2, bottom: 1, trailing: isWide ? 4 : 0))`, `IndicatorSidebarRow` `HStack(spacing: isWide ? 6 : 3)`, dot `isWide ? 7 : 5.5`, title `.lineLimit(1)` + `.minimumScaleFactor(0.75)`, `Spacer(minLength: 2)`, slot badge `.padding(.horizontal, isWide ? 4 : 3.5)` + `.layoutPriority(1)`, and row `.padding(.horizontal, isWide ? 8 : 4)`, `.padding(.vertical, 7)` so active dot, indicator name, slot badge, and UIKit `≡` drag handle render without truncation on `128pt`.
   - `ChartIndicatorsSubSlotSection.swift` (`slotNoticeBanner`, line 129): replace text with `"第 3、4 副图仅在竖屏单图放大时显示"` (removing old `"及大屏"` and trailing clause). Keep `SubChartCapacityPolicy` unchanged.
   - `SettingsChartIndicatorsDetailView.swift` (`subChartHeaderControls`, line 116): replace text with `"第 3、4 副图仅在竖屏单图放大时显示"`.
3. **Verify:** Run `swift test --package-path ios/Contracts --filter SettingsChartIndicatorsSourceGuardTests` → PASS (including `< 500` line count & `Binding` checks).

---

## Task 2: §1.3 Pure Horizontal Legend Layout + `.legendCandidate` Gesture Classifier (TDD)

**Files:**
- Modify (tests first):
  - `ios/Contracts/Tests/KlineTrainerContractsTests/Indicators/IndicatorLegendLayoutTests.swift`
  - `ios/Contracts/Tests/KlineTrainerContractsTests/Indicators/IndicatorLegendFusedTopBarTests.swift`
  - `ios/Contracts/Tests/KlineTrainerContractsTests/Indicators/DynamicChartGeometryTests.swift`
  - `ios/Contracts/Tests/KlineTrainerContractsTests/ChartEngine/SinglePanRouteTests.swift`
  - `ios/Contracts/Tests/KlineTrainerContractsTests/GestureClassifiersTests.swift`
- Modify (sources):
  - `ios/Contracts/Sources/KlineTrainerContracts/Indicators/IndicatorLegendLayout.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/Indicators/IndicatorLegendLayout+Wrapping.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/Indicators/IndicatorLegendLayout+FusedTopBar.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/Render/RenderStateBuilder.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/Render/RenderStateBuilder+Indicators.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/ChartEngine/GestureClassifiers.swift`

**Steps:**
1. **RED — Update pure layout & classifier tests:**
   - Remove old 2-row wrapping, `+N` overflow badge, `expandedMaxHeight`, `isMainExpanded`, `maxExpandedScrollOffset`, and expanded vertical drawer assertions from `IndicatorLegendLayoutTests.swift` and `IndicatorLegendFusedTopBarTests.swift`.
   - Add pure tests asserting:
     - Constant single-row `mainSafeBandHeight` and `mainRows.count <= 1` even with all main indicators (`MA`×5 + `BOLL` + `VWAP` / long parameter labels) enabled across `.fusedLeadingPeriodTrailingToggle`, `.legendOnly`, and `.legacyTrailingPeriod`.
     - Exact `mainScrollRect` bounds: fused `minX = mainFrame.minX + 54`, `maxX = mainFrame.maxX - 32`; legacy `minX = mainFrame.minX + 6`, `maxX = mainFrame.maxX - 52`; legendOnly `minX = mainFrame.minX + 6`, `maxX = mainFrame.maxX - 8`.
     - Exact `singleRowContentWidth(_:)`, `maxHorizontalScrollOffset(for:)` (`max(0, mainContentWidth - mainScrollRect.width)`), and `clampedHorizontalScrollOffset(_:for:)` (`0` when fitting; clamps non-finite/`<0` to `0` and `>max` to `max`).
     - `shouldBeginHorizontalLegendPan(at:legend:)` returns `true` iff `legend.mainSafeBandHeight >= 14`, `legend.maxHorizontalScrollOffset > 0`, and `legend.mainScrollRect.contains(point)`.
   - `DynamicChartGeometryTests.swift` (host-compiled): remove `isMainLegendExpanded: true/false` comparison (`RenderStateBuilder.make` no longer accepts `isMainLegendExpanded`); assert constant single-row `mainSafeBandHeight`, zero main-chart overlap, and `hasMainOverflow` when all main indicators exceed width.
   - Update `SinglePanRouteTests.swift` and `GestureClassifiersTests.swift`:
     - Test `.legendCandidate` on ambiguous `.began` when `legendScrollAccepted == true`.
     - Test `.legendCandidate` + `.horizontal` → `.legendScroll` (`forwardToLegendScroll == true`, `shouldFallThroughToChart == false`).
     - Test `.legendCandidate` + `.vertical` → `.chart` (`shouldFallThroughToChart == true`, `forwardToLegendScroll == false`).
     - Test non-overflow legend (`legendScrollAccepted == false`) falls straight to `.chart` / `.nodeDrag`.
     - Test `VerticalSwipeDragUpdate` emitted in `SinglePanStep.verticalDrag` on `.verticalRejected` (`.began`/`.changed`/ and `.ended`/`.cancelled` when `periodSwipe == nil`; suppressed at `.ended` when `periodSwipe != nil`) and emitted as `.cancelled` by `singlePanSupersede` when `lifecycle == .verticalRejected`.
   - Run `swift test --package-path ios/Contracts` (expected compile/RED failure).
2. **GREEN — Implement pure layout & classifiers:**
   - `IndicatorLegendLayout.swift`:
     - Replace `isMainExpanded: Bool` & `overflowBadgeRect: CGRect?` on `IndicatorLegendData` with `mainScrollRect: CGRect`, `mainContentWidth: CGFloat`, & `maxHorizontalScrollOffset: CGFloat`. Keep all real existing fields: `mainItems`, `mainRows` (always `0` or `1` row), `mainSafeBandHeight`, `mainHitRect`, `hasMainOverflow` (`maxHorizontalScrollOffset > 0`), `subChartRows`, `toggleIconRect`, `topBarRect`.
     - Simplify `IndicatorLegendLayout.build(...)` removing `mainExpanded` and `expandedMaxHeight` parameters.
     - Expose `singleRowContentWidth(_:)`, `maxHorizontalScrollOffset(contentWidth:viewportWidth:)`, `maxHorizontalScrollOffset(for:)`, `clampedHorizontalScrollOffset(_:for:)`, and `shouldBeginHorizontalLegendPan(at:legend:)`.
   - `IndicatorLegendLayout+Wrapping.swift` & `IndicatorLegendLayout+FusedTopBar.swift`:
     - Remove `wrapMainItems`, `collapseWithOverflowBadge`, `fusedOverflowBadgeRect`, `wrapFusedMainItems`, `collapseFusedWithOverflowBadge`, `resolvedExpandedCapHeight`, and `maxExpandedScrollOffset`.
     - Store `mainScrollRect`, `mainContentWidth`, and `maxHorizontalScrollOffset` in `MainLegendBandLayout` (`rows` holds 0 or 1 row `IndicatorLegendRow(items: mainItems, frame: ...)`): compute `mainContentWidth = IndicatorLegendLayout.singleRowContentWidth(items)` using `8pt` (`MainLegendMetrics.itemGap`) spacing and `maxHorizontalScrollOffset = IndicatorLegendLayout.maxHorizontalScrollOffset(contentWidth: mainContentWidth, viewportWidth: mainScrollRect.width)`.
     - Preserve fused ultra-compact vertical metrics (`18..24pt` matching `fusedVerticalMetrics`), legacy `21pt` (`14 + 4 + 3`), and legendOnly single-row band height.
   - `RenderStateBuilder.swift` & `RenderStateBuilder+Indicators.swift`:
     - Remove `isMainLegendExpanded` parameter and `expandedMaxHeight` computation; pass clean single-row `IndicatorLegendLayout.build(...)`.
   - `GestureClassifiers.swift`:
     - Update `SinglePanRoute` to `case chart, nodeDrag, legendCandidate, legendScroll`.
     - Update `SinglePanRouteStep` to include `let shouldFallThroughToChart: Bool` and `singlePanRouteStep(phase:cumulative:candidateAccepted:legendScrollAccepted:current:)` with direction-intent arbitration (`classifySingleFingerPan(translation: cumulative)`).
     - Add `VerticalSwipeDragUpdate: Equatable, Sendable` and `let verticalDrag: VerticalSwipeDragUpdate? = nil` on `SinglePanStep`, populated cleanly in `singlePanStep` & `singlePanSupersede` (no `drawingMode` references!).
3. **Verify:** Run `swift test --package-path ios/Contracts` → host tests PASS (`UIKit`-gated tests verified in Task 5 Mac Catalyst run).

---

## Task 3: §1.3 UIKit Horizontal Legend Rendering, Auto-Clamping & Pan Routing (TDD)

**Files:**
- Modify (tests first, `#if canImport(UIKit)`):
  - `ios/Contracts/Tests/KlineTrainerContractsTests/Indicators/IndicatorLegendScrollUIKitTests.swift`
  - `ios/Contracts/Tests/KlineTrainerContractsTests/Indicators/IndicatorLegendUIKitTests.swift`
  - `ios/Contracts/Tests/KlineTrainerContractsTests/Render/FusedTopBarUIKitTests.swift`
- Modify (sources):
  - `ios/Contracts/Sources/KlineTrainerContracts/Render/KLineView.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/Render/KLineView+IndicatorLegend.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/ChartEngine/ChartGestureArbiter.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/Render/ChartContainerView.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/Render/ChartContainerView+Legend.swift`

**Steps:**
1. **RED — Update UIKit tests (`#if canImport(UIKit)`):**
   - `IndicatorLegendScrollUIKitTests.swift`, `IndicatorLegendUIKitTests.swift`, `FusedTopBarUIKitTests.swift`:
     - Replace vertical expanded drawer / `+N` badge tests with horizontal single-row scrolling tests:
       - Dragging horizontally inside `mainScrollRect` when `maxHorizontalScrollOffset > 0` updates `horizontalLegendScrollOffset` cleanly, shifts rendered pixels (verified via `UIGraphicsImageRenderer` pixel diff / non-overflow boundary assertions), and never translates main K-line viewport (`visibleCount`/`scrollOffset`) or changes period.
       - Dragging vertically starting inside `mainScrollRect` breaks `.legendCandidate` → `.chart` and triggers `onVerticalSwipe` (period switch), zero dead-zone.
       - Dragging horizontally inside `mainScrollRect` when `maxHorizontalScrollOffset == 0` falls through to chart pan.
       - Crosshair active short-circuits pan before `onHandleLegendPan`.
       - Indicator toggle / tap-to-cycle / period switch / bounds resize auto-clamps `horizontalLegendScrollOffset` to `[0, maxHorizontalScrollOffset]`.
       - Fused mode tap anywhere on `legend.topBarRect` fires `onTogglePane` without expanding any vertical drawer.
       - UIKit measured single-row width parity vs conservative `IndicatorLegendLayout.measureTextWidth` (`actualMaxX <= conservativeMaxX` so scrolling to `maxHorizontalScrollOffset` completely reveals the last item inside `clipRect`).
2. **GREEN — Implement UIKit view, drawing, arbiter & coordinator:**
   - `KLineView.swift`:
     - Replace `expandedLegendScrollOffset` / `scrollExpandedLegend(by:)` / `syncExpandedLegendScrollOffset()` with `horizontalLegendScrollOffset` (clamped on set), `@discardableResult public func scrollHorizontalLegend(by deltaX: CGFloat) -> Bool`, and `syncHorizontalLegendScrollOffset()` called in `renderState.didSet`.
   - `KLineView+IndicatorLegend.swift`:
     - Remove `drawExpandedBackdrop` & `drawExpandedLegendScrollbar`.
     - Draw single-row main legend clipped strictly to `legend.mainScrollRect` (plus `applyLegendClip` respecting `periodBadgeRect` if applicable), translating item positions by `-scrollOffset`.
     - Align item spacing with `UIFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium)` while guaranteeing conservative layout measure >= UIKit rendered width.
     - Draw subtle trailing fade gradient (~12pt when `scrollOffset < maxScroll - 0.5`) and leading fade gradient (~8pt when `scrollOffset > 0.5`) inside `clipRect` using bar/panel background color.
   - `ChartGestureArbiter.swift`:
     - Rename `lastLegendPanTranslationY` → `lastLegendPanTranslationX`.
     - Wire `handleSinglePan` / `handleSinglePanForTesting` through `singlePanRouteStep(phase:cumulative:candidateAccepted:legendScrollAccepted:current:)`:
       - `.began`: pass `(legendOrigin, translation.x, .began)` purely as candidate acceptance probe (`shouldBeginHorizontalLegendPan`); when `legendAccepted == true`, set `lastLegendPanTranslationX = 0` without scrolling on `.began`.
       - On `.changed`/`.ended`/`.cancelled` when `routeStep.forwardToLegendScroll`: compute `deltaX = panIncrement(current: translation.x, last: lastLegendPanTranslationX)`, reset `lastLegendPanTranslationX = 0` on terminal, forward `(location, deltaX, ph)`.
       - When `routeStep.shouldFallThroughToChart`: run chart `singlePanStep(...)` as usual.
       - Zero `drawingMode` references inside `handleSinglePan` / `handleSinglePanForTesting`.
     - Update `supersedeSinglePanForMultitouch(in:)`: `.legendScroll` computes residual `deltaX`, forwards `.cancelled`, resets state & `lastLegendPanTranslationX = 0`; `.legendCandidate` resets state & `lastLegendPanTranslationX = 0` without forwarding.
   - `ChartContainerView.swift` & `ChartContainerView+Legend.swift`:
     - Remove `isMainLegendExpanded` and `syncMainLegendExpansion`.
     - Update `handleLegendPan` (`.began` returns `IndicatorLegendLayout.shouldBeginHorizontalLegendPan(...)`; `.changed`/`.ended`/`.cancelled` scrolls `-deltaX`) and `handleLegendTap` (in fused mode `topBarRect` triggers `onTogglePane`, otherwise `false`).
3. **Verify:** Run `swift test --package-path ios/Contracts` → host tests PASS (`UIKit`-gated tests verified in Task 5 Mac Catalyst run).

---

## Task 4: §1.4 Wenhua-Style Multi-Period Vertical Swipe Dynamic Slide Animation (TDD)

**Files:**
- Create (sources):
  - `ios/Contracts/Sources/KlineTrainerContracts/ChartEngine/PeriodSwipeTransitionLayout.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/UI/PeriodSwipeTransitionController.swift`
- Modify (sources):
  - `ios/Contracts/Sources/KlineTrainerContracts/ChartEngine/ChartGestureArbiter.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/Render/ChartContainerView.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingView.swift`
- Create (tests):
  - `ios/Contracts/Tests/KlineTrainerContractsTests/ChartEngine/PeriodSwipeTransitionLayoutTests.swift`
  - `ios/Contracts/Tests/KlineTrainerContractsTests/UI/PeriodSwipeTransitionUIKitTests.swift`

**Steps:**
1. **Task 4A (Host TDD) — `PeriodSwipeTransitionLayout.swift`:**
   - Write `PeriodSwipeTransitionLayoutTests.swift` first (RED): test `dampedDragOffset` (normal vs boundary caps, symmetry, non-finite/`panelHeight <= 0` returning `0`), `makeTransitionPlan` for `.dual`/`.single` `.up`/`.down`, rigid-body invariant `(0 - liveStartOffsetY) == (exitingEndOffsetY - exitingStartOffsetY)`, Reduce Motion returning `nil`.
   - Implement `PeriodSwipeTransitionLayout.swift` (`Foundation`/`CoreGraphics` only) and run `swift test --package-path ios/Contracts --filter PeriodSwipeTransitionLayoutTests` (GREEN).
2. **Task 4B (`#if canImport(UIKit)` TDD) — `PeriodSwipeTransitionController.swift`:**
   - `PeriodSwipeTransitionUIKitTests.swift`:
     - `canStep` boundary check vs switchable check for `.dual` & `.single`.
     - `updateDrag` damped `liveOffsetY`, `lastDragOffsetY` capture, Reduce Motion zeroing (tested deterministically via injected `isReduceMotionEnabled: () -> Bool`), mid-flight `.began` calling `cancelTransition()` first.
     - `performAnimatedSwitch`: boundary no-op skips snapshot & springs back; valid switch captures exiting panel snapshot, reads `dragOffset = lastDragOffsetY` cleanly before resetting `lastDragOffsetY = 0`, sets conveyor start/end offsets matching `PeriodSwipeTransitionLayout`, increments `generation`, clears snapshot only when `generation == token`; stale completion after `cancelTransition()` never clears a newer transition's snapshot.
     - Arbiter `onVerticalSwipeProgress` forwards `.verticalRejected` drag and suppresses at `.ended` when `periodSwipe != nil`.
     - End-to-end hosted `TrainingView` integration check verifying `periodSwipeController` is wired non-nil to both `ChartPanelsContainer` and `ChartContainerView` in production.
   - Implement `PeriodSwipeTransitionController.swift` (`#if canImport(UIKit)`, `import Observation`, `@Observable @MainActor public final class PeriodSwipeTransitionController`) with injectable `isReduceMotionEnabled: @Sendable () -> Bool = { UIAccessibility.isReduceMotionEnabled }` strictly per Spec §2.4.3 (`cancelTransition()`, `updateDrag`, `performAnimatedSwitch`, snapshot provider map, `.spring(response: 0.22, dampingFraction: 0.88)` spring-back, `.timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.26)` conveyor slide).
3. **Task 4C — View & Arbiter Wiring:**
   - `ChartGestureArbiter.swift`: add `public var onVerticalSwipeProgress: ((CGFloat, GesturePhase) -> Void)?`, forward `step.verticalDrag` from `handleSinglePan` / `handleSinglePanForTesting` and `supersedeSinglePanForMultitouch`.
   - `ChartContainerView.swift`: keep `public init(panel:engine:crosshairOwner:)` untouched; add defaulted `periodSwipeController: PeriodSwipeTransitionController? = nil` on internal `init`; wire `Coordinator.sync`, `dismantleUIView`, snapshot closure (`UIGraphicsImageRenderer` with opaque `view.currentPalette.background` + `view.draw(view.bounds)`), and dynamic `self.periodSwipeController` usage in `onVerticalSwipeProgress` and `onVerticalSwipe` (with fallback to direct `engine.switchPeriodCombo` when controller is `nil`).
   - `TrainingView.swift`:
     - Keep `DrawingTapHitShieldTests` & `TrainingViewShellSourceGuardTests` source-guard markers intact (`private var chartPanels: some View {`..`private func panel(_ id: PanelId)`, `struct ChartPanelsContainer<Upper: View, Lower: View>: View {`..`#if DEBUG`, `DrawingUpperPanelFrameKey`, `DrawingLowerPanelFrameKey`, `DrawingStylePanel(`).
     - Add `@State private var periodSwipeController = PeriodSwipeTransitionController()` inside `TrainingView`.
     - **Pass non-nil `periodSwipeController: periodSwipeController` in BOTH production call sites:** `TrainingView.chartPanels` (`ChartPanelsContainer(..., periodSwipeController: periodSwipeController)`) AND `TrainingView.panel(_ id:)` (`ChartContainerView(..., periodSwipeController: periodSwipeController)`). Keep the parameter defaulted to `= nil` on `ChartPanelsContainer.init` and `ChartContainerView.init` so existing test call sites (`DrawingLayoutInvariantTests`, `DrawingTapHitShieldTests`) compile and render unchanged!
     - Place `singlePanePeriodBar` outside the sliding clipped container in `.single` mode.
     - Wrap `.dual` outer measurement slots (`upperPanel` / `lowerPanel` `.background(GeometryReader { ... DrawingUpperPanelFrameKey / DrawingLowerPanelFrameKey ... })`) outside `.clipped()`, apply `.offset(y: periodSwipeController?.liveOffsetY ?? 0)` inside `.clipped()`, and overlay `exitingSnapshot` `Image(uiImage:)` (`allowsHitTesting(false)`, `.frame(height: exitingSnapshotHeight)`, `.offset(y: exitingOffsetY)`).
     - Call `periodSwipeController?.cancelTransition()` on `engine.paneMode` change and `.onDisappear`.
4. **Verify:** Run `swift test --package-path ios/Contracts` → host tests (`PeriodSwipeTransitionLayoutTests` + full non-UIKit suite) PASS (`PeriodSwipeTransitionUIKitTests` & all UIKit tests verified in Task 5 Mac Catalyst run).

---

## Task 5: Full Local Verification, Catalyst Baseline Sync, Pre-PR L2 Review & PR

1. **Host tests:** `swift test --package-path ios/Contracts 2>&1 | tee /tmp/host-test.log` → all pass, zero compiler warnings in `ios/Contracts/Sources/`.
2. **Mac Catalyst full test suite & baseline sync:**
   - Remove `/tmp/catalyst.xcresult` if present, then run:
     `cd ios/Contracts && xcodebuild test -scheme KlineTrainerContracts-Package -destination 'platform=macOS,variant=Mac Catalyst' -only-testing:KlineTrainerContractsTests -derivedDataPath /tmp/derived -resultBundlePath /tmp/catalyst.xcresult 2>&1 | tee /tmp/catalyst-build.log`
   - Regenerate Catalyst baselines and fixtures deterministically from observed outputs:
     - `python3 .github/scripts/uikit-expected-tests.py > .github/scripts/catalyst-uikit-baseline.txt`
     - `CATALYST_RESULT_BUNDLE=/tmp/catalyst.xcresult bash .github/scripts/catalyst-result-tests.sh /tmp/catalyst-build.log > .github/scripts/fixtures/all-passed.tests.json`
     - `cp /tmp/catalyst-build.log .github/scripts/fixtures/pass-main-current.log`
     - Update `.github/scripts/catalyst-total-baseline.txt`, `.github/scripts/catalyst-gate.test.sh` (test count / UIKit count expectations), and `docs/superpowers/acceptance/2026-09-01-finalize-alert-truthful-exit.md` to match the observed Catalyst executed count and UIKit baseline count.
   - Run `bash .github/scripts/catalyst-gate.test.sh` and `bash .github/scripts/catalyst-gate.sh /tmp/catalyst-build.log` → both PASS; confirm **0 warnings** in `ios/Contracts/Sources/`.
3. **iOS Simulator app build:**
   - `xcodebuild build -project ios/KlineTrainer/KlineTrainer.xcodeproj -scheme KlineTrainer -destination 'generic/platform=iOS Simulator' -derivedDataPath /tmp/app-derived CODE_SIGNING_ALLOWED=NO 2>&1 | tee /tmp/ios-sim-build.log` → BUILD SUCCEEDED, zero compiler warnings in `ios/Contracts/Sources/`.
4. **L2 Plan Review (now, before coding) and L2 Pre-PR Review (after all code/tests are verified and committed):**
   - Run `omp` L2 Plan Review on this Plan file, fix any Critical/Major issues to `PASS`, prepend `Review:` metadata block.
   - After final commit on `feat/b26-1-indicator-ui-legend-hscroll`, record `FINAL_SHA`, run `omp` L2 Pre-PR Review on full `git diff origin/main..HEAD` + verification logs, push branch, open PR via `gh pr create`, wait for `gh pr checks` green, and deliver final Chinese summary + **非程序员可执行中文真机验收清单**.
