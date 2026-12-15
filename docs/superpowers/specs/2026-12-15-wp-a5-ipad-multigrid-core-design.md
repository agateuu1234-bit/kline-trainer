# WP-A5 (`D2b-1`) Design Specification: iPad Multi-Grid `1×1~3×3` Layout Core, Active Red Border & Dynamic Per-Cell Sub-Chart Capacity

- **Work Package**: `WP-A5` (`D2b-1`)
- **Base Revision**: `origin/main @ 1bf67157` (`CONTRACT_VERSION = "1.23"`)
- **Branch**: `feat/wp-a5-ipad-multigrid-core`
- **Minimum OS Target**: `IPHONEOS_DEPLOYMENT_TARGET = 17.6` (`Package.swift` `.iOS(.v17)`), supporting 2017 iPad Pro (iPadOS 17.6/17.7), iPad mini 7, and iPadOS Split View / Slide Over.
- **Interactive Reference Prototype**: `docs/superpowers/mockups/2026-12-10-d2-ipad-adaptive-multigrid.html` (authoritative reference in sibling workspace `Task1`).

---

## 1. Scope & Non-Goals

### In Scope (`D2b-1`)
1. **iPad Independent Portrait/Landscape Multi-Grid Templates (`MultiGridLayoutConfig.swift`)**:
   - Strictly 7 legal templates: `1×1`, `1×2`, `2×1`, `2×2`, `2×3`, `3×2`, `3×3` (max 9 cells).
   - Independent portrait and landscape template persistence in `AppSettings` / `SettingsDAOImpl`, defaulting to `nil` (inherit legacy `PeriodPaneConfig` single/dual mode losslessly).
   - Automatic fallback to the largest compatible template with `cells <= N` when enabled or available period count `N < rows * cols` (e.g., legacy v2 6-period sets when `3×3` is configured).
   - Automatic Split View narrow-window degradation via `AdaptiveLayoutPolicy` back to standard dual/single pane without mutating the user's saved multi-grid preference.
   - iPhone completely ignores multi-grid configuration (100% zero regression).
2. **1–9 Panel State Generalization, Active Red Border & Crosshair Sync**:
   - Generalize `PanelId` (`.upper`, `.lower`, `.cell2`..`.cell8`), `PaneDisplayMode` (add `.multiGrid(MultiGridTemplate)`), `SessionPeriodPaneState` (backward-compatible optional `multiGridConfig` and `multiGridWindowStartIndex`), `TrainingEngine`, and `TrainingSessionCoordinator`.
   - Tap any visible cell, use the bottom bar active-cell selector, or press keyboard keys `1`–`9` to move the active red border; Buy / Sell / Hold / Observe / Review Step strictly execute on the active red-border cell's period (with safe visible-only fallback for `stepReviewForward`).
   - Reuse `WP-A4` `CrosshairSyncBridge`: long-press crosshair on any visible cell broadcasts across all other visible cells per Plan A (no future leakage, gentle auto-scroll, clean teardown).
   - Entering/exiting drawing mode, N-cell drawing shield lifecycle, and moving/panning/pinching/period-window-shifting in multi-grid operate cleanly without crashes, stale shields, or ghost lines/crosshairs.
3. **Dynamic Per-Cell Sub-Chart Capacity (`SubChartCapacityPolicy`)**:
   - Compute per-cell sub-chart limit (0–4) from live cell height on `.largeTabletOrDesktop` while preserving all existing `.single` / `.dual` and `.compactPhone` thresholds untouched.
   - Ensure 3-row grids (`3×2`, `3×3`) tighten sub-charts to `0–1` on compact cell heights so main K-line charts stay readable.
4. **iPad Global Settings & In-Session Quick Sheet**:
   - `SettingsPeriodPaneView`: on iPad (`deviceFamily == .padOrDesktop`), allow independent portrait and landscape grid template selection with live effective template and period assignment preview; on iPhone, remain unchanged.
   - `TrainingPeriodQuickSheet`: on iPad, allow session-scoped portrait/landscape grid template selection (without overwriting global settings) and "恢复全局" reset of both period order and multi-grid layout; on iPhone, remain unchanged.

### Explicit Non-Goals (Strictly Deferred to `WP-A6` / Other Packages)
- **NO** `2×4` or `3×4` templates.
- **NO** tapping any grid cell's top strip to temporarily zoom into `1×1` and restore back to the multi-grid (`WP-A6` `D2b-2`; existing 2-pane `.dual` ↔ `.single` toggle remains untouched and zero-regression).
- **NO** 9-pane dirty-rect frame-rate optimization or complex cross-cell drawing shield geometry redesign (`WP-A6` `D2b-2`). *(Note: N-cell correctness — frame tracking, fail-closed `.pending` shielding, and clean hidden-panel teardown — IS required in `WP-A5`; only `WP-A6` performance/dirty-rect tuning is deferred.)*
- **NO** edits to `backend/**`, `CONTRACT_VERSION` (`Models.swift` line 7), `docs/governance/m01-schema-versioning-contract.md`, `ModelsTests.swift`, or `RenderStateBuilderTests.swift`.

---

## 2. Core Contracts & Invariants

### 2.1 `MultiGridTemplate` & `PanelId` Mapping (`MultiGridLayoutConfig.swift`, `Models.swift`)
- `PanelId` in `Models.swift` extends to 9 cases while keeping existing raw values identical:
  - `.upper` (`"upper"`, `slotIndex = 0`)
  - `.lower` (`"lower"`, `slotIndex = 1`)
  - `.cell2`..`.cell8` (`"cell2"`..`"cell8"`, `slotIndex = 2...8`)
- `MultiGridTemplate: String, Codable, Equatable, Hashable, Sendable, CaseIterable`:
  - `.grid1x1` (`"1x1"`, 1×1 = 1)
  - `.grid1x2` (`"1x2"`, 1×2 = 2)
  - `.grid2x1` (`"2x1"`, 2×1 = 2)
  - `.grid2x2` (`"2x2"`, 2×2 = 4)
  - `.grid2x3` (`"2x3"`, 2×3 = 6)
  - `.grid3x2` (`"3x2"`, 3×2 = 6)
  - `.grid3x3` (`"3x3"`, 3×3 = 9)
- Unknown raw strings (such as `"2x4"` or `"3x4"`) fail `MultiGridTemplate(rawValue:)` and are discarded as `nil` in `MultiGridLayoutConfig.decodeTolerant(from:)`.
- `fallback(forAvailablePeriodCount count: Int, orientation:) -> MultiGridTemplate`:
  - `count <= 1` → `.grid1x1`.
  - `cellCount <= count` → `self`.
  - Otherwise choose the largest `cellCount <= count` among `MultiGridTemplate.allCases`, preferring aspect match with `self` when non-square, otherwise matching `orientation` (`.landscape` prefers `columns >= rows`; `.portrait` prefers `rows >= columns`).
- `clampedForMaxColumns(_ maxColumns: Int, orientation:) -> MultiGridTemplate`:
  - If `columns <= maxColumns`, returns `self`.
  - Otherwise returns the largest `cellCount <= self.cellCount` template with `columns <= maxColumns`, preferring `orientation` aspect on ties.

### 2.2 Persistence, Resume & Reconciliation Propagation (`AppSettings.swift`, `SettingsDAOImpl.swift`, `SessionPeriodState.swift`, `TrainingSessionCoordinator`)
- `MultiGridLayoutConfig`:
  - `portraitTemplate: MultiGridTemplate?` (`nil` = inherit `PeriodPaneConfig.defaultPaneMode`)
  - `landscapeTemplate: MultiGridTemplate?` (`nil` = inherit `PeriodPaneConfig.defaultPaneMode`)
  - `resolvedDesiredTemplate(for orientation:, fallbackPaneMode:)`: returns saved template if non-nil; otherwise `.dual` → `.grid1x2` (landscape) / `.grid2x1` (portrait), `.single` → `.grid1x1`.
- `SettingsDAOImpl`:
  - Stored under key `"multi_grid_layout_config"` via `saveDefaultableJSONSetting` (`DELETE` when equal to `.default`, JSON string otherwise).
  - Missing key → `.default` (both `nil`, 100% lossless migration).
  - Also cleared in `repairAllToDefaults`.
- `PaneDisplayMode`:
  - Adds `case multiGrid(MultiGridTemplate)` encoded with `kind = "multiGrid"` and `template = template.rawValue`; unknown `kind` continues to throw `DecodingError.dataCorruptedError`.
  - Helper properties:
    - `isMultiPanel: Bool` (`true` for `.dual` and `.multiGrid(t)` where `t.cellCount >= 2`; `false` for `.single` and `.multiGrid(.grid1x1)`).
    - `visiblePanels: [PanelId]` (`.single(p) -> [p]`, `.dual -> [.upper, .lower]`, `.multiGrid(t) -> t.panelIds`).
    - `visiblePanelCount: Int` (`visiblePanels.count`).
    - `multiGridTemplate: MultiGridTemplate?`.
- **Unconditional `SessionPeriodPaneState` Propagation Contract**:
  - `SessionPeriodPaneState` adds `public var multiGridConfig: MultiGridLayoutConfig? = nil` and `public var multiGridWindowStartIndex: Int? = nil`, decoded with `decodeIfPresent` so legacy `PendingTraining` / `PendingReplay` records decode losslessly (`nil` defaults).
  - **Every** `SessionPeriodPaneState` initializer, `SessionPeriodPlanner` branch (`resolveInitialSessionState`, `resolveFreshSession`, `reconcileDualPane`, `reconcileSinglePane`, `reconcileMultiGrid`, `stepMultiGrid`, `applySessionPeriodOrder`), and `TrainingEngine.sessionPeriodPaneState` MUST explicitly propagate `multiGridConfig` and `multiGridWindowStartIndex` (never dropping them by reconstructing only the 4 legacy fields!).
  - **Initial & Resume Period Derivation for Slots `0...8`**:
    - Legacy pending/replay (`multiGridConfig == nil` and `paneMode` is `.dual` or `.single`): preserves exact legacy `upperPeriod`, `lowerPeriod`, `paneMode`, `activePanel` behavior.
    - Fresh session (`isResume == false`): seeds `sessionMultiGridConfig` from `settings.settings.multiGridLayoutConfig`.
    - Resume session (`isResume == true`): restores `sessionMultiGridConfig` from `savedPending?.periodPaneState?.multiGridConfig ?? .default` and `multiGridWindowStartIndex` from `savedPending?.periodPaneState?.multiGridWindowStartIndex ?? 0` (clamped to `0...max(0, available.count - cellCount)`).
    - When `paneMode` is `.multiGrid(let template)` on resume or reconciliation:
      - `clampedWindowStart = min(max(0, savedWindowStart), max(0, available.count - template.cellCount))`
      - Slots `0..<template.cellCount` receive `available[clampedWindowStart + i]` (when `available.count >= template.cellCount`; otherwise `template` falls back first via `fallback(forAvailablePeriodCount:)`).
      - Remaining hidden slots `.upper`/`.lower` stay populated with valid periods from `available`; hidden `.cell2`..`.cell8` are cleared/unused.
      - `activePanel` is clamped into `paneMode.visiblePanels` (preserving the period if still visible, else defaulting to `visiblePanels.first ?? .upper`).
      - `TrainingSessionCoordinator` / `+Replay` / `+Review` pass `initialMultiGridConfig`, `initialMultiGridWindowStartIndex`, and `initialPaneMode` / `initialActivePanel` through to `TrainingEngine.make` and persist `engine.sessionPeriodPaneState` on every `saveProgress` / `saveReplayProgress`.

### 2.3 Split View, Adaptive Column Policy & Atomic Layout Commit Protocol (`AdaptiveLayoutPolicy.swift`, `MultiGridLayoutConfig.swift`, `TrainingEngine+MultiGrid.swift`, `TrainingView.swift`)
- `MultiGridAdaptivePolicy`:
  - `minimumMultiGridWidth: CGFloat = 560`
  - `minimumThreeColumnWidth: CGFloat = 720`
  - `minimumMultiGridHeight: CGFloat = 420`
  - `maxAllowedColumns(deviceFamily:containerSize:isCompactHorizontalSizeClass:) -> Int?`:
    - Returns `nil` when `deviceFamily != .padOrDesktop`, or `isCompactHorizontalSizeClass == true`, or bounds are non-finite / `< 560pt` wide / `< 420pt` tall.
    - Returns `2` when `560 <= width < 720`.
    - Returns `3` when `width >= 720 && height >= 420`.
- `MultiGridLayoutResolver.resolve(...) -> ResolvedPadGridLayout`:
  - Inputs: `deviceFamily`, `containerSize`, `isCompactHorizontalSizeClass`, `config: MultiGridLayoutConfig`, `availableOrder: [Period]`, `fallbackPaneMode: DefaultPaneMode`, `anchorPeriod: Period?`, `preferredWindowStart: Int`.
  - When `deviceFamily == .phone`: `usesMultiGrid = false`, `degradedForSplitView = false`.
  - When `deviceFamily == .padOrDesktop`:
    - Let `desiredTemplate = config.resolvedDesiredTemplate(for: orientation, fallbackPaneMode: fallbackPaneMode)`.
    - **Explicit `1×1` invariant**: If `desiredTemplate == .grid1x1` (`cellCount == 1`) or `availableOrder.count <= 1`, `effectiveTemplate = .grid1x1`, `usesMultiGrid = false`, `degradedForSplitView = false` at **every** window size (never expanded to `.dual` in Split View).
    - Otherwise (`desiredTemplate.cellCount >= 2` and `availableOrder.count >= 2`):
      - If `maxAllowedColumns == nil` (Split View narrow window / Slide Over): degrade to standard 2-pane (`orientation == .landscape ? .grid1x2 : .grid2x1`), `usesMultiGrid = false`, and set `degradedForSplitView = (desiredTemplate.cellCount >= 4)`.
      - Else: clamp `desiredTemplate` via `clampedForMaxColumns(maxCols, orientation:)` and then via `fallback(forAvailablePeriodCount: availableOrder.count, orientation:)`. If resulting `cellCount >= 4`, `usesMultiGrid = true`; else `usesMultiGrid = false`.
    - Assigns `assignedPeriods` cleanly from `availableOrder` starting at `resolvedWindowStartIndex` (anchoring `anchorPeriod` inside the visible slice when possible and clamping to `0...max(0, availableOrder.count - effectiveTemplate.cellCount)`).
- **Owner & Atomic Commit Protocol (`TrainingEngine.applyPadGridLayout(_:)`)**:
  - **Single Authoritative Mutator**: `TrainingEngine.applyPadGridLayout(_ resolved: ResolvedPadGridLayout)` is the sole entry point mutating `paneMode`, visible panel periods, `multiGridWindowStartIndex`, and `activePanel` in response to resolved iPad layouts.
  - **Explicit `PadGridLayoutSyncKey` & Triggers (`TrainingView` + `TrainingPeriodQuickSheet`)**:
    - Define `PadGridLayoutSyncKey: Equatable = (orientation, desiredTemplate, isCompactHorizontalSizeClass, maxAllowedColumns, availableSessionPeriodOrder)` — intentionally **excluding** `periodStateRevision`.
    - `TrainingView` invokes `engine.applyPadGridLayout(resolved)` ONLY on:
      1. `TrainingView.onAppear` (initial iPad session synchronization after resume/fresh start).
      2. `PadGridLayoutSyncKey` changes (4-way rotation, Split View / Slide Over enter/resize/exit, global `settings.multiGridLayoutConfig` change, `engine.sessionMultiGridConfig` change, or `availableSessionPeriodOrder` change).
      3. Explicit `TrainingPeriodQuickSheet` grid selection or "恢复全局" reset actions.
  - **2-Pane Manual Toggle Preservation (Normal AND Split-View-Degraded)**:
    - When `resolved.usesMultiGrid == false` (covering BOTH normal 2-cell configs and `resolved.degradedForSplitView == true` degraded 2-cell Split View layouts), if the current `paneMode` is already a 2-pane/1-pane toggle mode (`.dual` or `.single`) and `PadGridLayoutSyncKey` has NOT changed since the last applied sync key, `TrainingView` suppresses re-applying `resolved` (and therefore ignores `periodStateRevision` bumps emitted by manual `togglePaneMode`).
    - Thus, toggling `dual → single → dual` inside narrow Split View preserves `.single`/`.dual` untouched; widening Split View later changes `maxAllowedColumns` / `isCompactHorizontalSizeClass` (changing `PadGridLayoutSyncKey`), which automatically restores the desired `.multiGrid`.
  - **Desired vs Effective Persistence**:
    - `engine.sessionMultiGridConfig` holds the **desired** portrait/landscape config and is NEVER overwritten by Split View degradation.
    - `applyPadGridLayout` updates ONLY the **effective** `paneMode`, visible panel states, `multiGridWindowStartIndex`, and `activePanel`.
    - Because `autosave` saves both `sessionMultiGridConfig` (desired) and `paneMode` (effective), widening Split View (or resuming on full-screen iPad) restores the desired multi-grid automatically.
  - **Atomic Side Effects on Change**: If effective `paneMode`, visible periods, or `windowStartIndex` change:
    1. Stop all instantiated animators across all slots and clean up removed-slot transient state before changing visibility.
    2. Commit or cancel any active drawing text edit, reconcile drawing session (`restoreDrawingSessionAfterPeriodChange()`), clear primary/synced crosshairs, and clear any active `tradeStrip` (`TrainingView` observers + engine invariants).
    3. Anchor `activePanel` to the panel holding the previously active period if still visible; otherwise clamp `activePanel` into `paneMode.visiblePanels[0]`.
    4. Bump `periodStateRevision` and reconcile `visibleCount` / `autoTracking` offsets for newly assigned periods.

### 2.4 Dynamic Sub-Chart Capacity (`SubChartCapacityPolicy.swift`)
- Existing `.compactPhone` and `.largeTabletOrDesktop` (`.single`, `.dual`) thresholds (`300 / 230 / 160 / 110`) remain byte-for-byte unchanged so `SubChartCapacityPolicyTests` passes without modification.
- For `.multiGrid(let template)` on `.largeTabletOrDesktop`:
  - `panelHeight == nil || !panelHeight.isFinite`: `template.rows >= 3 ? 1 : 2`.
  - With live `panelHeight`:
    - `>= 420` → `4`
    - `>= 370` → `3`
    - `>= 295` → `2`
    - `>= 210` → `1`
    - `< 210` → `0`
  - For `.multiGrid(let template)` on `.compactPhone` (defensive): `template.cellCount >= 2 ? phonePortraitDualOrLandscapeMax : fullCapacityMax`.

### 2.5 Engine Generalization & Invariants (`TrainingEngine.swift`, `TrainingEngine+MultiGrid.swift`)
- **Unconditional Active-Panel Invariant**: `activePanel ∈ paneMode.visiblePanels` MUST hold unconditionally for every mode (`.single`, `.dual`, and every `.multiGrid` including `.grid1x1`), enforced at `init`, resume/decode, `setActivePanel`, `togglePaneMode`, `switchPeriodCombo`, `applySessionPeriodOrder`, and `applyPadGridLayout`.
- **Panel State & Lazy Animators**:
  - Keep `upperPanel` and `lowerPanel` as stored `@Observable` properties; store `.cell2`..`.cell8` in `extraPanelStates: [PanelId: PanelViewState]`.
  - Keep `init` eagerly calling `decelerationDriverFactory` **only twice** (for `.upper` and `.lower`) to preserve test invariants on driver creation count; store `decelerationDriverFactory` and instantiate animators for `.cell2`..`.cell8` lazily on first `animator(for:)` access.
  - **Visible-Only Gesture/Linkage Fan-Out vs All-Instantiated Teardown**:
    - Gesture/render/tick linkage (`propagateLinkage`, `advanceTick`, `applyTrade`) operates strictly on `visiblePanels` (with `followers(of leader:)` = `visiblePanels.filter { $0 != leader }`).
    - `stopAllDeceleration()`, `settleDeceleration(initiatedBy:)`, `onSceneActivated()`, and visibility-change cleanup MUST stop and reset **all instantiated animators** (`.upper`, `.lower`, and any created `.cell2`..`.cell8`) and purge `activeBounds`, `dragRaw`, `pinchBase`, `activeHorizontalOverscrollEdge`, `lastRenderedBounds` for every slot removed from `visiblePanels` BEFORE visibility updates, then invoke `propagateLinkage(fromLeader:)` only if the initiating panel is visible.
- **Trade, Hold/Observe & Review Step (Separated Contracts)**:
  - **Trade / Normal Hold / Normal Observe**: `buy(panel:shares:)`, `sell(panel:shares:)`, and `holdOrObserve(panel:)` accept the caller's target panel (production UI passes `engine.activePanel`); defensively clamp any non-visible panel argument to `activePanel`, then delegate to private `advanceAndAccount(panel: effectivePanel)` to advance by `stepsForPeriod(period(of: effectivePanel))` without mutating `activePanel` (resetting `.tradeTriggered` and `resetOffsetAfterAutoTracking` across visible/instantiated panels).
  - **`stepReviewForward()` (no-arg)**: Under `guard flow.canAdvance()`, selects the finest (`minimum stepsForPeriod > 0`) panel strictly within `paneMode.visiblePanels` and calls private `advanceAndAccount(panel: target)` directly without changing `activePanel`; no-op if every visible panel has `stepsForPeriod == 0`.
  - **`stepReviewForward(panel requested: PanelId)`**: Under `guard flow.canAdvance()`:
    - In 1-cell modes (`.single(let visiblePanel)` or `.multiGrid(.grid1x1)`): advances `visiblePanel` via `advanceAndAccount(panel: visiblePanel)` iff `stepsForPeriod > 0`.
    - In multi-panel modes (`visiblePanels.count >= 2`): resolves `target = visiblePanels.contains(requested) ? requested : activePanel`; if `stepsForPeriod(period(of: target)) > 0`, calls `advanceAndAccount(panel: target)`; otherwise falls back strictly in `visiblePanels` order to the first visible panel with `stepsForPeriod > 0` and calls `advanceAndAccount(panel: fallback)` (never advancing hidden panels, never mutating `activePanel`; no-op if all visible panels are exhausted).
    - Expected tick deltas: requested case advances by `stepsForPeriod(period(of: target))`; finest case advances by `min_{p in visiblePanels, steps(p)>0} stepsForPeriod(period(of: p))`; active-exhausted fallback advances by `stepsForPeriod(period(of: firstNonExhaustedVisiblePanel))` and leaves `activePanel` unchanged.
- **Vertical Period Window Shifting (`switchPeriodCombo`)**:
  - In `.multiGrid(let template)`: shifts `multiGridWindowStartIndex` by `±1` within `0...max(0, available.count - template.cellCount)`, updates all visible panels, keeps `activePanel` clamped inside `visiblePanels`, and cleans up active text edits/drawings via `restoreDrawingSessionAfterPeriodChange()`.
- `togglePaneMode(for:)` remains a clean no-op (returning `.switched(paneMode)`) when already in `.multiGrid` (single-cell zoom belongs to `WP-A6`).

### 2.6 Crosshair Sync, N-Cell Drawing Shields & UI Controls
- **Crosshair Sync**: `CrosshairSyncBridge` and `ChartContainerView+CrosshairSync.swift` activate synced crosshair across all visible cells whenever `engine.paneMode.isMultiPanel` (`>= 2` visible cells); changing `paneMode` or `periodStateRevision` clears all primary and synced crosshairs with zero residue.
- **N-Cell Drawing Frame Registry, Shared Fail-Closed Shield Accessor & Consumer Migration**:
  - `DrawingSession` stores explicit tri-state `PanelShield` maps for BOTH shields indexed by `panel.slotIndex` (`0...8`):
    - Style panel: `shield: [Int: PanelShield]` + `isStylePanelShieldActive: Bool`.
    - Text input bar: authoritative `textInputShieldStates: [Int: PanelShield]` (`.pending`, `.rect(CGRect)`, `.unshielded`) + `isTextInputShieldActive: Bool`, keeping `textInputShields: [Int: CGRect]` strictly synchronized as a compatibility projection (`r` iff `.rect(r)`, removed otherwise) so existing tests (e.g. `DrawingTapHitShieldTests`) stay intact.
  - **Exact State Transitions (Style & Text-Input Shields Symmetric)**:
    - **Clear** (`clearAllShields()` / `clearTextInputShields()`): sets `is*ShieldActive = false` and clears the state dict (and `textInputShields`).
    - **Pending** (`setStylePanelPending(panels:)` / `setTextInputShieldPending(panels:)`): sets `is*ShieldActive = true`, writes `.pending` for every visible panel (explicitly overwriting any prior `.rect` or `.unshielded`), and removes stale entries from `textInputShields`.
    - **Resolved** (`applyResolvedStyleShields(_:)` / `applyResolvedTextInputShields(_:)`): sets `is*ShieldActive = true`, prunes non-visible slots, writes `.rect(r)` for intersecting panels (and updates `textInputShields[slot] = r`), and writes explicit `.unshielded` (NOT `nil`) for resolved non-intersecting panels (removing `textInputShields[slot]`).
    - **Visible-Panel Reconciliation** (`DrawingSession.reconcileVisiblePanels(_ visiblePanels: [PanelId])`): clears `viewportMappers`, `shield`, `textInputShieldStates`, `textInputShields`, `pendingAnchorPanel`, `activeTextEdit?.panel`, and `selectedPanel` for any panel no longer in `visiblePanels` (and clears all 0–8 slots in `clearAllShields()` / `clearTextInputShields()`).
  - **Single Shared Fail-Closed Shield Accessor (`DrawingSession.isPointShielded(_ point: CGPoint, on panel: PanelId) -> Bool`)**:
    - Looks up `slot = panel.slotIndex` (`0...8`):
    - Style shield (`shield[slot]`): `.pending` → `true`; `.rect(r)` → `if r.contains(point) { return true }`; `.unshielded` → continue; `nil` → `if isStylePanelShieldActive { return true }` (fail-closed if active without resolved entry).
    - Text-input shield (`textInputShieldStates[slot]`): `.pending` → `true`; `.rect(r)` → `if r.contains(point) { return true }`; `.unshielded` → continue; `nil` → `if isTextInputShieldActive { return true }` else if compatibility `textInputShields[slot]?.contains(point) == true { return true }`.
  - **Explicit Consumer Migration**:
    - `DrawingEditRouter.passesPanelShields(session:panel:point:)` (`DrawingEditRouter.swift:134-145`) delegates directly to `!session.isPointShielded(point, on: panel)`.
    - `ChartContainerView.Coordinator.isPointShielded(_:in:)` (`ChartContainerView.swift:846-857`) delegates directly to `session.isPointShielded(point, on: panel)`.
    - `ChartContainerView.Coordinator.handleDrawingTap(at:clampToMainPlotTop:)` (`ChartContainerView.swift:890-898`) delegates to `session.isPointShielded(point, on: panel)`.
    - Drawing creation & overlay filtering migrate from binary `panel == .upper ? 0 : 1` to `panel.slotIndex` (`DrawingEditRouter.swift:578,634` and `RenderStateBuilder.swift:306,401`).
  - `ChartPanelsContainer` / `MultiGridChartContainer` tracks `panelFrames: [PanelId: CGRect]` in `"chart"` coordinate space for all visible panels (pruning stale keys whenever `visiblePanels` changes).
  - `DrawingShieldGeometry` adds `MultiGridPanelShieldResolution` (`clearAll`, `pendingAll`, `resolved([PanelId: DrawingSession.PanelShield])`), `resolveMultiGridStyleShields(visiblePanels:stylePanelVisible:overlayFrame:panelFrames:)`, and `resolveMultiGridTextInputShields(visiblePanels:showsTextInputBar:overlayFrame:panelFrames:)`:
    - When visibility flag is `false` → returns `.clearAll`.
    - When visibility flag is `true` AND (`overlayFrame == nil` OR any panel in `visiblePanels` lacks a frame in `panelFrames`) → returns `.pendingAll`, which calls `set*Pending(panels: visiblePanels)` and overwrites any prior `.rect` or `.unshielded` with `.pending` (never leaking a stale rect or `.unshielded`).
    - When all visible panel frames and `overlayFrame` are present → computes per-panel `.rect(local)` or explicit `.unshielded` for every visible panel.
    - Existing 2-pane `resolveTextInputShields` (`DrawingTextInputShieldResolution`: `.clearAll`, `.hold`, `.resolved`) remains intact for `DrawingShieldGeometryTests.swift` compatibility (`DrawingUpperPanelFrameKey` & `resolveStyleShields` likewise remain intact on `.single`/`.dual` for existing source guards), while `TrainingView.refreshTextInputShields()` routes `.multiGrid` through `resolveMultiGridTextInputShields` AND handles all three `.single`/`.dual` outcomes deterministically without leaving stale rectangles:
      - `.clearAll` → `engine.drawingSession.clearTextInputShields()`
      - `.hold` → `engine.drawingSession.setTextInputShieldPending(panels: engine.paneMode.visiblePanels)` (explicitly writes `.pending` across visible panels, clears `textInputShields`, and sets `isTextInputShieldActive = true` fail-closed — NEVER silent `return`)
      - `.resolved(let upper, let lower)` → `engine.drawingSession.applyResolvedTextInputShields(...)` (writing `.rect(r)` or explicit `.unshielded` for visible panels and pruning hidden slots).
- **Keyboard Shortcuts (`TrainingKeyboardShortcutPolicy`)**:
  - Keys `"1"`..`"9"` map strictly via 1-based indexing: for integer `n` in `1...9`, if `context.paneMode.isMultiPanel` (`visiblePanelCount >= 2`) and `n <= context.paneMode.visiblePanelCount`, action is `.selectActivePanel(context.paneMode.visiblePanels[n - 1])`; otherwise `nil`.
- **UI Presentation (`TrainingView`, `TradeActionBar`, `ReviewControlBar`, `SettingsPeriodPaneView`, `TrainingPeriodQuickSheet`)**:
  - `TrainingView` renders `MultiGridChartContainer` inside `ChartPanelsContainer` when `case .multiGrid(let template) = engine.paneMode`, drawing `1pt` grid dividers and `2pt` active red border (`TrainingPanelHighlight.shouldShowRedBorder`) only on `activePanel`.
  - `TradeActionBar` and `ReviewControlBar` show a compact `Menu` pill in `.multiGrid` to pick any visible slot `.upper`..`.cell8`, while `.dual` segmented picker and `.single` badge remain untouched.
  - `SettingsPeriodPaneView` and `TrainingPeriodQuickSheet` present `PadMultiGridSettingsSection` only when `deviceFamily == .padOrDesktop`.

---

## 3. Acceptance & Verification Matrix

All new unit and UIKit tests live in **independent new test files** (zero edits to `ModelsTests.swift` or `RenderStateBuilderTests.swift`; contract-preserving updates to `TrainingViewShellSourceGuardTests.swift`, `DrawingTapHitShieldTests.swift` [lines `154-156,186-188` migrating `ChartContainerView.swift` literal `session.shield[` checks to `session.isPointShielded(` while verifying fail-closed `shield[` / `textInputShieldStates[` handling inside `DrawingSession.swift` and keeping all `resolveStyleShields` / `DrawingUpperPanelFrameKey` / behavioral assertions intact], and exhaustive switch cases in `TrainingEnginePeriodPaneTests.swift` are permitted while retaining all existing single/dual assertions and adding multi-grid assertions):

| Coverage Area | Test File | Required Assertions |
|---|---|---|
| 7 templates, invalid `2x4`/`3x4` rejection, fallback & Split View | `Tests/.../Models/MultiGridLayoutConfigTests.swift` | All 7 templates `(rows, cols, cellCount, panelIds)`; `decodeTolerant` drops `"2x4"`/`"3x4"`; legacy `AppSettings`/`SettingsDAOImpl` `nil` & roundtrip; fallback for `N = 9, 6 (v2), 5, 4, 3, 2, 1`; Split View narrow (`320/375/438pt` / compact), medium (`678pt` max 2 cols), explicit `1×1` stays single at narrow widths, iPhone ignores multi-grid. |
| Per-cell dynamic sub-chart capacity | `Tests/.../Geometry/MultiGridCapacityTests.swift` | iPad mini 7, 2017 iPad Pro 10.5", iPad Pro 12.9" portrait & landscape across `1×1`..`3×3`; `nil`/non-finite heights (`>=3` rows → 1, else 2); main chart height stays readable; `.single`/`.dual` & `.compactPhone` thresholds unchanged. |
| Engine 1–9 generalization, resume, step, shortcuts, sheets | `Tests/.../TrainingEngineMultiGridTests.swift` | Driver factory count == 2 at init + lazy extra animators; hidden-slot animator stop & transient cleanup; active-panel invariant across all modes incl. `1×1`; buy/sell/hold/observe bound to red-border cell period without mutating `activePanel`; `stepReviewForward()` finest-visible & `stepReviewForward(panel:)` visible-only fallback + exact tick deltas (requested, finest, exhausted-target fallback); vertical window shift (`switchPeriodCombo`); legacy & multi-grid `PendingTraining`/`PendingReplay` resume roundtrips; Split View degrade & restore without losing desired `sessionMultiGridConfig`; degraded-Split-View `dual → single → dual` manual toggle preservation regression; keyboard `1`–`9` 1-based indexing; Settings & QuickSheet logic. |
| Live UIKit 4/9-cell render, crosshair sync, shields & active-cell UI | `Tests/.../Render/MultiGridRenderAndSyncUIKitTests.swift` | 4-cell (`2×2`) & 9-cell (`3×3`) `ChartContainerView` + `KLineView` render with dynamic sub-chart limits; visible-cell tap activation, bottom-bar `Menu` slot selection, and exclusive single red-border presentation across `.upper`..`.cell8`; `CrosshairSyncBridge` broadcast across all visible cells + clean clear; drawing mode entry/exit & `.cell2`/`.cell8` style + text-input shield touch-enforcement (`DrawingEditRouter` & `ChartContainerView`): (a) resolved non-intersecting `.unshielded` allows valid taps while bar/panel is visible, (b) intersecting `.rect` blocks inside and allows outside, (c) missing geometry after prior `.rect` returns `.pendingAll` (multi-grid) / `.hold -> setTextInputShieldPending` (`.dual`/`.single` 2-pane regression) overwriting `.rect` and blocking touches everywhere fail-closed, (d) `clearTextInputShields()` / `clearAllShields()` / `reconcileVisiblePanels` cleanly clears hidden slots with zero ghost shields/lines. |
| Build, Catalyst & Quality Gates | CLI verification | `swift test --package-path ios/Contracts` (including preserved source guards & single/dual tests), Mac Catalyst `xcodebuild test` + synced baselines + `catalyst-gate.test.sh` & `catalyst-gate.sh` (`GATE PASS`, 0 `Sources/` warnings), iPhone & iPad Simulator `xcodebuild build`, `./scripts/quality-check.sh --incremental --swift --base-ref origin/main`. |
