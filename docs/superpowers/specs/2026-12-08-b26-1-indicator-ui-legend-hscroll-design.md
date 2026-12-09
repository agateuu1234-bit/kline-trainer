# B2.6.1 Design Spec: Indicator Sidebar Widening + Sub-Chart Notice Refinement + Constant Single-Row Horizontal-Scrolling Main Legend + Wenhua-Style Vertical Period Swipe Transition

- **Date:** 2026-12-08
- **Base Commit:** `323afb58069286f58c60cee504d1d40e08a2c070` (`origin/main`, B2.6 PR #275)
- **Branch:** `feat/b26-1-indicator-ui-legend-hscroll`
- **Workflow / Review Tier:** W3 — Full (Spec L2, Plan L2, Pre-PR L2)

```text
Review: Spec docs/superpowers/specs/2026-12-08-b26-1-indicator-ui-legend-hscroll-design.md
Tier: L2
Reviewer requested: omp / opencode-go / glm-5.3 / high
Runtime observed: opencode-go/glm-5.3, omp CLI exit 0, tools=[read, grep, glob], Round 1 stopReason=stop; Rounds 2-3 --no-session print mode PASS
Reason: Multi-surface design covering SwiftUI indicator sidebar/notice copy, pure legend layout + gesture direction-intent arbitration, UIKit clipped rendering, and cross-panel SwiftUI/UIKit vertical period swipe slide transition
Outcome: PASS (Round 1 2 Major + 7 Minor resolved; Round 2 1 Major + 2 Minor resolved; Round 3 verified PASS with 0 remaining findings)
Rounds: 3 / 3 / 6
Failed invocations: 0
Fallback / escalation: none
Budget extensions: none
Unresolved blockers: none
```

---

## 1. Scope & Non-Goals

### In Scope
1. **§1.1 Indicator Management Left Sidebar Widening (`SettingsChartIndicatorsView`):**
   - Widen narrow-screen (`proxy.size.width < 520`) left column from `84pt` to **`128pt`** and wide-screen (`>= 520`) from `176pt` to **`188pt`**.
   - Tighten row horizontal spacing and insets so indicator name, active dot, sub-chart slot badge (`1·2`), and UIKit edit-mode reorder handle `≡` (`~32–36pt`) remain completely legible without severe truncation, while keeping the right parameter detail pane comfortable on iPhone portrait screens.
2. **§1.2 Sub-Chart Slot Notice Copy Unification:**
   - Standardize the slot 3/4 visibility notice in **both** `ChartIndicatorsSubSlotSection.swift` (replacing the entire current string `"第 3、4 副图仅在竖屏单屏及大屏下显示；各槽位支持多选并点击图面顺序轮播。"`) and `SettingsChartIndicatorsDetailView.swift` (replacing `"第 3、4 副图仅在竖屏单屏及大屏下显示"`) to:
     **"第 3、4 副图仅在竖屏单图放大时显示"**
   - Preserve `SubChartCapacityPolicy` runtime behavior unchanged.
   - **Intentional Scope Note (iPad Deferral):** Consistent with B2.6's locked non-goal ("No iPhone landscape full layout or iPad split-view implementation beyond providing the `SubChartCapacityPolicy` interface"), iPad adaptive UI is not shipped yet; the user explicitly locked this unified copy for the current iPhone-targeted release and deferred hiding this notice on iPad large screens to the future iPad client PR.
3. **§1.3 Constant Single-Row Main Legend + Horizontal Scrolling:**
   - Replace the 2-row collapsed legend wrapping, `+N` overflow badge, and vertical expanded drawer (`isMainExpanded` / `expandedLegendScrollOffset`) with a **constant single-row height** main legend band (`1` row when non-empty; `0` items when empty/naked only removes items—in `.fusedLeadingPeriodTrailingToggle`, top bar still reserves `24pt` single-row height; in `.legacyTrailingPeriod`, empty items still reserve 1 row for period label if `hasPeriodLabel == true`; in `.legendOnly`, empty items yield `0` height).
   - Provide platform-independent single-row horizontal content width measurement, horizontal scroll viewport (`mainScrollRect`), `maxHorizontalScrollOffset`, safe clamping (`clampedHorizontalScrollOffset`), and horizontal pan hit-testing (`shouldBeginHorizontalLegendPan`).
   - In `KLineView` / `KLineView+IndicatorLegend`, clip strictly to `mainScrollRect` (preserving period pill & `⤢` button in fused mode, and excluding `periodBadgeRect` in legacy mode), translate the single row horizontally by `-scrollOffset`, and draw subtle edge fade indicators when `maxHorizontalScrollOffset > 0` without obscuring period pill or `⤢`.
   - Auto-clamp `horizontalLegendScrollOffset` whenever `renderState` updates (indicator changes, tap-to-cycle, period switches, bounds changes).
   - Route `ChartGestureArbiter.onHandleLegendPan` with **direction-intent arbitration** (only latching `.legendScroll` on clear horizontal intent `|dx| > |dy| * 1.5`; falling through to `.chart` on vertical intent) so horizontal legend drag (`deltaX`) never conflicts with chart pan, vertical period swipe, crosshair mode, drawing mode, tap-to-cycle, or `⤢` pane toggle.
   - Remove obsolete 2-row wrapping, `+N` badge, and vertical expanded drawer state/code/tests.
4. **§1.4 Wenhua-Style Multi-Period Vertical Swipe Dynamic Slide Animation:**
   - When switching timeframes via single-finger vertical swipe in multi-period charts (both `.dual` and `.single` modes), add a smooth Wenhua-style follow-finger drag + conveyor-belt vertical transition animation:
     - **Live follow-finger drag:** Once vertical swipe latches (`verticalRejected`), track `translation.y` with asymptotic damping (`PeriodSwipeTransitionLayout.dampedDragOffset`)—lighter travel when stepping in that direction is valid (`canStep`), stiffer rubber-band resistance when at the first/last period boundary.
     - **Valid period switch transition:** Capture an opaque snapshot of the exiting panel's `KLineView` immediately before `engine.switchPeriodCombo(direction:)`, verify the period pair actually changed (D31 no-op boundary guard), then animate both the exiting snapshot and the live panel container in rigid-body lockstep (`(0 - liveStartOffsetY) == (exitingEndOffsetY - exitingStartOffsetY)`):
       - In `.dual` mode: swiping up (`.up` → `.toLarger`) slides the exiting upper panel out upward while the lower panel glides up into the upper slot and the new lower panel slides in from the bottom; swiping down (`.down` → `.toSmaller`) slides in the opposite direction.
       - In `.single` mode: swiping up/down slides the exiting panel out while the new period panel slides in smoothly across the panel viewport (with `SinglePanePeriodBar` fixed above the clipped viewport).
     - **Boundary / short-flick / cancel:** Springs `liveOffsetY` back to `0` cleanly without creating a transition plan or leaving residual snapshots.
     - **Accessibility & rapid-swipe safety:** Respect `UIAccessibility.isReduceMotionEnabled` (bypassing both live follow-drag and transition slide animation when enabled), cancel any in-flight transition cleanly before starting a new drag, and guard animation completion cleanup with a monotonic `generation` counter.

### Non-Goals
- No backend changes, no `CONTRACT_VERSION` edits, and no edits to frozen Wave 0 governance docs (`docs/governance/m01-*`, `m04-*`, `m05-*`).
- No change to `SubChartCapacityPolicy` capacity rules or adding iPad notice suppression in this PR (deferred per §1.2).
- No change to `TrainingView.init` or `ChartContainerView` public `init(panel:engine:crosshairOwner:)`.
- No modification to `DrawingGestureSourceGuardTests` invariants (`handleSinglePan` remains `drawingMode`-agnostic; `switchPeriodCombo` retains inline D31 guard ordering).

---

## 2. Detailed Design

### 2.1 §1.1 Left Sidebar Widening (`SettingsChartIndicatorsView.swift`)
- `let leftWidth: CGFloat = isWide ? 188 : 128` (doc comment updated from `176pt / 84pt` to `188pt / 128pt`).
- Narrow-screen row ergonomics:
  - `listRowInsets(EdgeInsets(top: 1, leading: isWide ? 6 : 2, bottom: 1, trailing: isWide ? 4 : 0))` so UIKit's right-aligned reorder control `≡` does not waste extra trailing inset.
  - `IndicatorSidebarRow`:
    - `HStack(spacing: isWide ? 6 : 3)`
    - Active dot: `isWide ? 7 : 5.5`
    - Title: `font(.system(size: isWide ? 12.5 : 11.5, weight: isSelected ? .bold : .medium))`, `.lineLimit(1)`, `.minimumScaleFactor(0.75)`
    - `Spacer(minLength: 2)`
    - Slot badge (`1·2`): `.padding(.horizontal, isWide ? 4 : 3.5)`, `.layoutPriority(1)` so slot numbers never collapse before title truncation.
    - Row internal padding: `.padding(.horizontal, isWide ? 8 : 4)`, `.padding(.vertical, 7)`.
- File remains `< 500` lines and passes Swift 6.1.2 `Binding(get:set:)` lexical safety checks.

### 2.2 §1.2 Sub-Chart Slot Notice Copy
- `ChartIndicatorsSubSlotSection.swift`:
  - `slotNoticeBanner` text becomes `"第 3、4 副图仅在竖屏单图放大时显示"` (removing `"及大屏"` and the trailing multi-select/tap clause per unified notice requirement).
- `SettingsChartIndicatorsDetailView.swift`:
  - `subChartHeaderControls` footer text becomes `"第 3、4 副图仅在竖屏单图放大时显示"`.
- `SettingsChartIndicatorsSourceGuardTests.swift`:
  - Update `"176"` / `"84"` guards to `"188"` / `"128"`.
  - Update both notice string guards to `"第 3、4 副图仅在竖屏单图放大时显示"` and add negative assertions ensuring `"及大屏"` is absent from both UI files.

### 2.3 §1.3 Constant Single-Row Main Legend & Horizontal Scrolling
1. **Pure Layout & Scroll Math (`IndicatorLegendLayout.swift`, `IndicatorLegendLayout+Wrapping.swift`, `IndicatorLegendLayout+FusedTopBar.swift`):**
   - `MainLegendBandLayout` & `IndicatorLegendData`:
     - Remove `isExpanded` / `isMainExpanded` and `overflowBadgeRect`.
     - Fields:
       - `rows` / `mainRows: [IndicatorLegendRow]` (0 or 1 row holding all `mainItems`)
       - `safeBandHeight` / `mainSafeBandHeight: CGFloat` (constant 1-row height: `24pt` normal fused, `18..24pt` ultra-compact fused when `40 <= height < 93`, `21pt` normal legacy/legendOnly, `0` if `mainFrame.height` cannot fit 1 row; `<= floor(mainFrame.height * maxBandHeightRatio)` in legacy/legendOnly).
       - `hitRect` / `mainHitRect: CGRect` (non-scrolling header hit rect; in fused mode equals `topBarRect`, in legacy/legendOnly equals full top band `(minX, minY, width, safeBandHeight)`).
       - `mainScrollRect: CGRect` (single-row horizontal scroll hit & clip rect):
         - `.fusedLeadingPeriodTrailingToggle`: `x = mainFrame.minX + 54`, `width = max(0, mainFrame.width - 54 - 32)`, `y = mainFrame.minY`, `height = singleRowHeight`
         - `.legendOnly`: `x = mainFrame.minX + 6`, `width = max(0, mainFrame.width - 6 - 8)`, `y = mainFrame.minY`, `height = safeBandHeight`
         - `.legacyTrailingPeriod`: `x = mainFrame.minX + 6`, `width = max(0, mainFrame.width - 6 - 52)`, `y = mainFrame.minY`, `height = safeBandHeight`
       - `mainContentWidth: CGFloat` (`singleRowContentWidth(items)` = sum of `measureTextWidth` + `(count - 1) * 8pt`).
       - `maxHorizontalScrollOffset: CGFloat` (`max(0, mainContentWidth - mainScrollRect.width)`).
       - `hasOverflow` / `hasMainOverflow: Bool` (`maxHorizontalScrollOffset > 0`).
       - `toggleIconRect: CGRect`, `topBarRect: CGRect`.
   - Public pure functions on `IndicatorLegendLayout`:
     - `singleRowContentWidth(_ items: [IndicatorLegendItem]) -> CGFloat`
     - `maxHorizontalScrollOffset(contentWidth: CGFloat, viewportWidth: CGFloat) -> CGFloat`
     - `maxHorizontalScrollOffset(for legend: IndicatorLegendData) -> CGFloat`
     - `clampedHorizontalScrollOffset(_ offset: CGFloat, for legend: IndicatorLegendData) -> CGFloat`
     - `shouldBeginHorizontalLegendPan(at point: CGPoint, legend: IndicatorLegendData) -> Bool` (requires `legend.mainSafeBandHeight >= 14`, `legend.maxHorizontalScrollOffset > 0`, `legend.mainScrollRect.contains(point)`).
   - Remove `expanded` / `expandedMaxHeight` / `isMainLegendExpanded` from `IndicatorLegendLayout.build`, `resolveMainBand`, `RenderStateBuilder.make`, and `RenderStateBuilder+Indicators.swift`.

2. **UIKit Rendering (`KLineView.swift`, `KLineView+IndicatorLegend.swift`):**
   - `KLineView`:
     - Replace `expandedLegendScrollOffset` / `scrollExpandedLegend(by:)` with `public var horizontalLegendScrollOffset: CGFloat = 0` (clamped on set) and `@discardableResult public func scrollHorizontalLegend(by deltaX: CGFloat) -> Bool`.
     - In `renderState.didSet`, auto-clamp `horizontalLegendScrollOffset` via `syncHorizontalLegendScrollOffset()`.
   - `KLineView+IndicatorLegend`:
     - Draw fused top bar chrome, period pill, and `⤢` / `⤡` icon when `showsFusedTopBar`.
     - Clip to `legend.mainScrollRect` (plus `applyLegendClip` excluding `periodBadgeRect` if applicable), translate single row by `-scrollOffset`, and draw all items intersecting `[clipRect.minX, clipRect.maxX]`.
     - Measure actual rendered item widths using `UIFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium)` while keeping `IndicatorLegendLayout.measureTextWidth` conservative (`estimated >= UIKit` width, so `maxHorizontalScrollOffset` always reaches the final item completely).
     - When `legend.maxHorizontalScrollOffset > 0`: draw subtle horizontal edge fade gradients inside `clipRect` (trailing fade ~12pt when `scrollOffset < maxScroll - 0.5`; leading fade ~8pt when `scrollOffset > 0.5`) matching the bar background so hidden content is signaled cleanly without touching the period pill or `⤢` button.

3. **Direction-Intent Arbitration & Gesture Routing (`GestureClassifiers.swift`, `ChartGestureArbiter.swift`, `ChartContainerView.swift`, `ChartContainerView+Legend.swift`):**
   - **Zero-Conflict Legend vs Vertical Period Swipe Arbitration (`GestureClassifiers.swift`):**
     - Update `SinglePanRoute` to add `.legendCandidate` alongside `.chart`, `.nodeDrag`, and `.legendScroll`.
     - `SinglePanRouteStep` adds `shouldFallThroughToChart: Bool` (`true` whenever route is `.chart` or transitions out of `.legendCandidate` to `.chart`).
     - In `singlePanRouteStep(phase:cumulative:candidateAccepted:legendScrollAccepted:current:)`:
       - At `.began`:
         - If `legendScrollAccepted` (touch-down inside `mainScrollRect` with `maxHorizontalScrollOffset > 0`):
           - Inspect `classifySingleFingerPan(translation: cumulative)`:
             - `.horizontal`: immediately latch `.legendScroll` (`forwardToLegendScroll = true`).
             - `.vertical`: immediately fall through to `.chart` (`shouldFallThroughToChart = true`).
             - `.ambiguous`: enter `.legendCandidate` (`forwardToLegendScroll = false`, `shouldFallThroughToChart = false`).
         - Else if `candidateAccepted`: latch `.nodeDrag`.
         - Else: `.chart` (`shouldFallThroughToChart = true`).
       - At `.changed`:
         - If `current == .legendCandidate`:
           - Inspect `classifySingleFingerPan(translation: cumulative)`:
             - `.horizontal`: latch `.legendScroll` (`forwardToLegendScroll = true`).
             - `.vertical`: fall through to `.chart` (`shouldFallThroughToChart = true`).
             - `.ambiguous`: stay `.legendCandidate`.
         - If `current == .legendScroll`: keep `.legendScroll`, `forwardToLegendScroll = true`.
         - If `current == .nodeDrag`: keep `.nodeDrag`, `forwardToNodeDrag = true`.
         - If `current == .chart`: keep `.chart`, `shouldFallThroughToChart = true`.
       - At `.ended` / `.cancelled`:
         - Reset `route = .chart`; emit `forwardToLegendScroll = (current == .legendScroll)`, `forwardToNodeDrag = (current == .nodeDrag)`, `shouldFallThroughToChart = (current == .chart)`. (If `.legendCandidate` terminates before exceeding threshold, resets cleanly to `.chart` with no scroll or chart pan.)
   - **Arbiter Horizontal Legend Forwarding (`ChartGestureArbiter.swift`):**
     - Rename `lastLegendPanTranslationY` → `lastLegendPanTranslationX`.
     - `onHandleLegendPan`: `(CGPoint, CGFloat, GesturePhase) -> Bool` forwards horizontal `deltaX`:
       - At `.began`: pass `(legendOrigin, translation.x, .began)` strictly as an acceptance probe (`shouldBeginHorizontalLegendPan`). When `legendAccepted == true` (entering either `.legendCandidate` or `.legendScroll`), initialize `lastLegendPanTranslationX = 0` without mutating scroll offset at `.began`.
       - On `.changed` / `.ended` / `.cancelled` when `routeStep.forwardToLegendScroll == true`: compute `deltaX = panIncrement(current: translation.x, last: lastLegendPanTranslationX)` (so the first `.changed` captures the full cumulative `translation.x` even on R14 immediate `.began` latch), set `lastLegendPanTranslationX = (ph == .ended || ph == .cancelled) ? 0 : translation.x`, and call `onHandleLegendPan?(location, deltaX, ph)`.
       - In `supersedeSinglePanForMultitouch(in:)`:
         - If `singlePanRouteState == .legendScroll`: read `transX = singlePanRecognizer?.translation(in: view).x ?? lastLegendPanTranslationX`, compute `deltaX = panIncrement(current: transX, last: lastLegendPanTranslationX)`, forward `_ = onHandleLegendPan?(loc, deltaX, .cancelled)`, reset `singlePanRouteState = .chart` and `lastLegendPanTranslationX = 0`, toggle recognizer `isEnabled`.
         - If `singlePanRouteState == .legendCandidate`: reset `singlePanRouteState = .chart`, `lastLegendPanTranslationX = 0`, toggle recognizer `isEnabled`.
         - Keep `handleSinglePan` / `handleSinglePanForTesting` completely free of `drawingMode` (`DrawingGestureSourceGuardTests`).
   - **Coordinator Legend Handlers (`ChartContainerView+Legend.swift`):**
     - Remove `isMainLegendExpanded` and `syncMainLegendExpansion`.
     - `handleLegendPan(at point: CGPoint, deltaX: CGFloat, phase: GesturePhase, in view: KLineView?) -> Bool`:
       - `.began`: return `IndicatorLegendLayout.shouldBeginHorizontalLegendPan(at: point, legend: legend)` (pure acceptance probe; does not scroll prematurely while ambiguous).
       - `.changed`, `.ended`, `.cancelled`: if `deltaX != 0`, call `view.scrollHorizontalLegend(by: -deltaX)` (dragging left `deltaX < 0` increases `horizontalLegendScrollOffset`, revealing right-side items); return `true`.
     - `handleLegendTap(at point: CGPoint, in view: KLineView?) -> Bool`:
       - In fused mode (`showsFusedTopBar == true`), tapping anywhere on `legend.topBarRect` triggers `onTogglePane?()` and returns `true`; in `.legendOnly` / `.legacyTrailingPeriod`, returns `false`.
     - Crosshair mode exits first (`crosshairMode` short-circuits pan before `onHandleLegendPan`).

### 2.4 §1.4 Wenhua-Style Multi-Period Vertical Swipe Dynamic Slide Animation
1. **Pure Kinematics (`PeriodSwipeTransitionLayout.swift`):**
   - `PeriodSwipeTransitionPlan: Equatable, Sendable`:
     - `exitingPanel: PanelId`
     - `liveStartOffsetY: CGFloat`
     - `exitingStartOffsetY: CGFloat`
     - `exitingEndOffsetY: CGFloat`
     - `duration: TimeInterval` (`0.26`)
   - `dampedDragOffset(rawTranslationY:canSwitchInDirection:panelHeight:) -> CGFloat`:
     - Returns `0` if `!rawTranslationY.isFinite || !panelHeight.isFinite || panelHeight <= 0 || rawTranslationY == 0`.
     - Smooth asymptotic damping `sign * maxTravel * (1 - exp(-absY / scale))`:
       - When `canSwitchInDirection == true`: `maxTravel = panelHeight * 0.32`, `scale = max(60, panelHeight * 0.45)`.
       - When `canSwitchInDirection == false` (boundary): `maxTravel = panelHeight * 0.14`, `scale = max(48, panelHeight * 0.35)`.
   - `makeTransitionPlan(paneMode:swipe:currentDragOffsetY:panelHeight:dividerHeight:reduceMotion:) -> PeriodSwipeTransitionPlan?`:
     - Guard `panelHeight.isFinite && panelHeight > 0 && !reduceMotion`.
     - Clamp `dragY = currentDragOffsetY.isFinite ? currentDragOffsetY : 0`.
     - `stride = panelHeight + max(0, dividerHeight)` in `.dual`, `stride = panelHeight` in `.single`.
     - **`.dual` + `.up`** (`upper ← old lower`, `lower ← new`):
       - `exitingPanel = .upper`
       - `liveStartOffsetY = stride + dragY`
       - `exitingStartOffsetY = dragY`
       - `exitingEndOffsetY = -stride`
       - Rigid-body invariant: `(0 - liveStartOffsetY) == -(stride + dragY) == (exitingEndOffsetY - exitingStartOffsetY)`.
     - **`.dual` + `.down`** (`lower ← old upper`, `upper ← new`):
       - `exitingPanel = .lower`
       - `liveStartOffsetY = -stride + dragY`
       - `exitingStartOffsetY = stride + dragY`
       - `exitingEndOffsetY = 2 * stride`
       - Rigid-body invariant: `(0 - liveStartOffsetY) == (stride - dragY) == (exitingEndOffsetY - exitingStartOffsetY)`.
     - **`.single(visible)` + `.up`**: `exitingPanel = visible`, `liveStartOffsetY = panelHeight + dragY`, `exitingStartOffsetY = dragY`, `exitingEndOffsetY = -panelHeight`.
     - **`.single(visible)` + `.down`**: `exitingPanel = visible`, `liveStartOffsetY = -panelHeight + dragY`, `exitingStartOffsetY = dragY`, `exitingEndOffsetY = panelHeight`.

2. **Gesture Progress Hook (`GestureClassifiers.swift`, `ChartGestureArbiter.swift`):**
   - `VerticalSwipeDragUpdate: Equatable, Sendable` (`translationY: CGFloat`, `phase: GesturePhase`) added to `SinglePanStep` as `let verticalDrag: VerticalSwipeDragUpdate? = nil`.
   - Emitted by `singlePanStep` when `lifecycle == .verticalRejected` on `.began`, `.changed`, and `.ended`/`.cancelled` (when `periodSwipe == nil`); also emitted by `singlePanSupersede` as `.cancelled` if `lifecycle == .verticalRejected`.
   - `ChartGestureArbiter.onVerticalSwipeProgress: ((CGFloat, GesturePhase) -> Void)?` forwards `(vDrag.translationY, vDrag.phase)`.
   - `DrawingGestureSourceGuardTests` preserved: zero `drawingMode` or `panPolicyInDrawingMode` references in `handleSinglePan` / `singlePanStep`.

3. **Transition Controller & Concrete View Integration (`PeriodSwipeTransitionController.swift`, `ChartContainerView.swift`, `TrainingView.swift`):**
   - **Declaration & Ownership / Wiring:**
     - `@Observable @MainActor public final class PeriodSwipeTransitionController` using Swift Observation (`@Observable`) so SwiftUI invalidates `ChartPanelsContainer` on `liveOffsetY`, `exitingSnapshot`, `exitingSnapshotHeight`, and `exitingOffsetY` changes and animates transitions via `withAnimation`.
     - `TrainingView` holds `@State private var periodSwipeController = PeriodSwipeTransitionController()`.
     - Passed via defaulted optional parameter `periodSwipeController: PeriodSwipeTransitionController? = nil` into `ChartPanelsContainer` (keeping `DrawingLayoutInvariantTests` call site unchanged) and `ChartContainerView`'s internal `init` (keeping `ChartContainerView` public `init` and `TrainingView.init` unchanged).
     - `Coordinator.sync(...)` updates `self.periodSwipeController` and registers `(panel, snapshotClosure)` (using `UIGraphicsImageRenderer` filled with opaque `view.currentPalette.background` + `view.draw(view.bounds)`); `dismantleUIView` unregisters.
     - `Coordinator.attach` reads `self.periodSwipeController` dynamically inside `arbiter.onVerticalSwipeProgress` and `arbiter.onVerticalSwipe`.
   - **Controller Lifecycle & Safety:**
     - `cancelTransition()`: increments `generation &+= 1` (invalidating any in-flight completion closure), and synchronously resets `liveOffsetY = 0`, `lastDragOffsetY = 0`, `exitingSnapshot = nil`, `exitingSnapshotHeight = 0`, and `exitingOffsetY = 0` without starting a new animation.
     - `canStep(direction:engine:)` queries `SessionPeriodPlanner.stepDual` (when `.dual`) or `SessionPeriodPlanner.stepSingle` (when `.single`).
     - `updateDrag(translationY:phase:engine:panelHeight:)`:
       - Respects `UIAccessibility.isReduceMotionEnabled`: if true, `liveOffsetY = 0`, `lastDragOffsetY = 0`, returns immediately.
       - On `.began` when an animation or drag offset is active (`exitingSnapshot != nil` or `liveOffsetY != 0`): calls `cancelTransition()` first so the new drag starts from `0` without mid-flight visual jump.
       - On `.began` / `.changed`: computes `canSwitch` for direction `(translationY < 0 ? .toLarger : .toSmaller)`, sets `liveOffsetY` and `lastDragOffsetY` to `PeriodSwipeTransitionLayout.dampedDragOffset(...)`.
       - On `.ended` / `.cancelled`: resets `lastDragOffsetY = 0` and springs `liveOffsetY` back to `0` inside `withAnimation(.spring(response: 0.22, dampingFraction: 0.88))`.
     - `performAnimatedSwitch(swipe:engine:panelHeight:dividerHeight:)`:
       - Checks `canStep(direction: periodDirection(for: swipe), engine: engine)` BEFORE snapshot capture; if `false` (boundary), resets `lastDragOffsetY = 0`, springs `liveOffsetY` back to `0` via `withAnimation(.spring(response: 0.22, dampingFraction: 0.88))` (when not Reduce Motion), and calls `engine.switchPeriodCombo` (which is a clean no-op).
       - If `canStep == true`: captures exiting panel snapshot (`exitingPanel = (.dual && .up) -> .upper`, `(.dual && .down) -> .lower`, `.single(p) -> p`), captures `dragOffset = lastDragOffsetY`, resets `lastDragOffsetY = 0`, calls `engine.switchPeriodCombo(direction: periodDirection(for: swipe))`, and verifies `(upperPanel.period, lowerPanel.period)` changed.
       - If unchanged (defensive guard) or `UIAccessibility.isReduceMotionEnabled` or `makeTransitionPlan(...) == nil`: discards snapshot, sets `liveOffsetY = 0`, `exitingOffsetY = 0`.
       - Otherwise: sets `exitingSnapshot`, `exitingSnapshotHeight = panelHeight`, `liveOffsetY = plan.liveStartOffsetY`, `exitingOffsetY = plan.exitingStartOffsetY`, increments `generation &+= 1` to `token`, and runs `withAnimation(.timingCurve(0.22, 1.0, 0.36, 1.0, duration: plan.duration))` animating `liveOffsetY -> 0` and `exitingOffsetY -> plan.exitingEndOffsetY`, with completion clearing `exitingSnapshot` iff `self.generation == token`.
   - **Concrete `ChartPanelsContainer` Structure:**
     - `singlePanePeriodBar` sits above the sliding clipped region in `.single` mode so it never slides with the chart.
     - For `.dual`: wrap `upperPanel()` and `lowerPanel()` in un-offset outer measurement slots carrying `.background(GeometryReader { ... DrawingUpperPanelFrameKey / DrawingLowerPanelFrameKey ... })` (so drawing tap hit-shields remain anchored to true layout frames and `DrawingLayoutInvariantTests` remains pixel-identical), while the visual panel stack inside `.clipped()` applies `.offset(y: periodSwipeController?.liveOffsetY ?? 0)` and renders the `exitingSnapshot` `Image(uiImage:)` overlay (`allowsHitTesting(false)`, `.frame(height: exitingSnapshotHeight)`, `.offset(y: exitingOffsetY)`).
     - Call `periodSwipeController?.cancelTransition()` on `engine.paneMode` change and `.onDisappear`.

---

## 3. Risks, Invariants & Verification Strategy
- **Swift 6.1.2 Binding Guard & Line Budget:** `SettingsChartIndicatorsView.swift`, `ChartIndicatorsSubSlotSection.swift`, and `SettingsChartIndicatorsDetailView.swift` remain `< 500` lines and pass `SettingsChartIndicatorsSourceGuardTests`.
- **Drawing & Layout Invariants:** `DrawingLayoutInvariantTests` renders `ChartPanelsContainer` via `ImageRenderer` with default `periodSwipeController: nil` and `liveOffsetY == 0`, preserving exact pixel-identical frames across all states. During the transient 0.26s slide and live drag, drawing tap hit-shields stay anchored to the un-offset outer measurement slots while visual panels slide, avoiding transient geometry churn and preserving layout invariants. `DrawingGestureSourceGuardTests` and `TrainingViewShellSourceGuardTests` remain 100% intact.
- **Catalyst Gate Sync:** Adding/removing UIKit & host tests changes `catalyst-uikit-baseline.txt` and `catalyst-total-baseline.txt`; both, along with `.github/scripts/fixtures/*`, `.github/scripts/catalyst-gate.test.sh`, and `docs/superpowers/acceptance/2026-09-01-finalize-alert-truthful-exit.md`, will be regenerated/updated from the actual Mac Catalyst `xcodebuild test` run and verified with `catalyst-gate.test.sh` and `catalyst-gate.sh`.
