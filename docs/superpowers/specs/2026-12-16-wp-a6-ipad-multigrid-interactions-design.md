# WP-A6 (`D2b-2`) Design Specification: iPad Multi-Grid Interactions, Custom Sub-Chart Capacity, Smart Snap Loupe, Period Swipe Feel & 9-Pane Perf/Shield Hardening

- **Work Package**: `WP-A6` (`D2b-2`)
- **Base Revision**: `origin/main @ 9ebd5af8` (includes PR #295 `WP-B4` and PR #296 `WP-A5`, `CONTRACT_VERSION = "1.24"`)
- **Branch**: `feat/wp-a6-ipad-multigrid-interactions`
- **Minimum OS Target**: `IPHONEOS_DEPLOYMENT_TARGET = 17.6` (`Package.swift` `.iOS(.v17)`), supporting 2017 iPad Pro (iPadOS 17.6/17.7), iPad mini 7, and iPadOS Split View / Slide Over.

---

## 1. Scope, Red Lines & Invariants

### In Scope (`D2b-2`)
1. **Per-Cell Temporary `1×1` Zoom & Lossless Restore** (`WP-A5` carry-over #1):
   - Every cell in multi-grid (`2×2`, `2×3`, `3×2`, `3×3`, or cross-orientation `1×2`/`2×1`) has a top-bar button to temporarily zoom into `1×1` single-pane view and a single-pane bar button to restore the exact pre-zoom multi-grid layout & `multiGridWindowStartIndex`.
   - Active red border and Buy / Sell / Hold / Observe / Step period binding stay attached to the zoomed cell cleanly.
   - Boundary convergence: rotation, Split View narrow/wide resize, QuickSheet grid template change, period order/combination change, or unfinished drawing draft confirmation never leave ghost zoom states or corrupted active panels.
   - Existing 2-pane `.dual <-> .single` toggle and explicit `1×1` template remain 100% zero regression.
2. **User-Configurable Sub-Chart Capacity (`横屏 / 竖屏 × 1 / 2 / 3 行`)** (`WP-A5` carry-over #2):
   - 6 independent groups: portrait/landscape × 1/2/3 rows.
   - Per-group options: `自动` / `0` / `1` / `2` / `3` / `4` (legacy settings and older JSON/DB payloads decode losslessly as `自动`).
   - `自动` preserves WP-A5 height-based dynamic degradation (`SubChartCapacityPolicy`) verbatim; manual `0~4` enforces the user's cap (bounded by actual enabled indicators) even on 3-row landscape/portrait grids.
   - Exposed in both global `SettingsPeriodPaneView` and in-session `TrainingPeriodQuickSheet` on iPad (`deviceFamily == .padOrDesktop`).
   - iPhone portrait/landscape behavior remains 100% zero regression.
3. **Multi-Grid Drawing Snap Loupe (`DrawingLoupeGeometry` / `DrawingLoupeView`)** (`WP-A5` carry-over #3):
   - Landscape (`safeBounds.width > safeBounds.height`) keyed by multi-grid **column count** (`1`, `2`, `3`), with 3-column center-cell handedness avoidance (`右手` -> leftmost col; `左手` -> rightmost col).
   - Portrait (`safeBounds.width <= safeBounds.height`) keyed by multi-grid **row count** (`1`, `2`, `3`), **ignoring handedness** (bottom row -> center row; center row -> top row; top row -> center row).
   - Temporary `1×1` zoomed `.single(.cell2..cell8)` reuses standard single-pane loupe geometry.
4. **Multi-Grid Vertical Period Swipe Animations & Feel Config Integration**:
   - All legal multi-grid templates (`2×2`, `2×3`, `3×2`, `3×3`, etc.) execute full animated vertical period switching & boundary bounce through `PeriodSwipeTransitionController`, honoring all 6 `PeriodSwipePreset`s (`baseline`, `wenhuaReplica`, `wenhuaSteady`, `dampedSpring`, `interactiveDrag`, `parallaxLayered`), 3 `PeriodSwipeSpeedScale`s (`1.0x`, `1.35x`, `1.7x`), boundary bounce, unified haptics, mid-flight interruption chaining, and horizontal inertia isolation.
   - Single-pane (including temporary zoomed `.cell2..cell8`) and dual-pane (vertical & horizontal) swipe feel remain 100% zero regression.
5. **9-Pane (`3×3`) Performance Governance & Cross-Cell Drawing Shield Hardening**:
   - Per-slot observation isolation & O(1) render input fingerprint memoization so 120Hz pan/pinch/deceleration in one `3×3` cell triggers zero unnecessary synchronous redraws on the other 8 cells, while preserving `CrosshairSyncBridge` cross-cell synchronization.
   - Cross-cell drawing shields remain fail-closed and exact across style panel loupe suppression, temporary `1×1` zoom transitions, Split View / rotation resizes, and unfinished-draft period-switch confirmation alerts.

### Hard Red Lines (Prohibited)
- ❌ **NO** `2×4`, `3×4`, or `> 9` cell templates.
- ❌ **NO** edits to `backend/**`, `CONTRACT_VERSION`, `docs/governance/m01-schema-versioning-contract.md`, `ModelsTests.swift`, or `RenderStateBuilderTests.swift`.
- ❌ **NO** unguarded iOS 18+ APIs (`IPHONEOS_DEPLOYMENT_TARGET = 17.6`).
- ✅ **0** compiler warnings in `ios/Contracts/Sources/`.
- ✅ Preserve existing static source-guard invariants (`DrawingTapHitShieldTests.swift`, `DrawingGestureSourceGuardTests.swift`, `TrainingViewShellSourceGuardTests.swift`).

---

## 2. Detailed Design by Slice

### 2.1 Slice 1: Per-Cell Temporary `1×1` Zoom & Lossless Restore
- **State Model (`MultiGridZoomRestoreState` in `Models/MultiGridZoomState.swift`)**:
  - `public struct MultiGridZoomRestoreState: Equatable, Sendable`:
    - `public let template: MultiGridTemplate`
    - `public let windowStartIndex: Int`
    - `public let zoomedPanel: PanelId`
    - `public let originPeriod: Period`
  - Held on `TrainingEngine`: `public private(set) var multiGridZoomRestoreState: MultiGridZoomRestoreState? = nil` and computed `public var isTemporarilyZoomedFromMultiGrid: Bool { multiGridZoomRestoreState != nil }`.
  - **Persistence Invariant (`TrainingEngine.sessionPeriodPaneState`)**:
    - Temporary zoom is transient session UI state. When `let restore = multiGridZoomRestoreState`, `sessionPeriodPaneState` serializes the underlying multi-grid state (`paneMode: .multiGrid(restore.template)`, `multiGridWindowStartIndex: restore.windowStartIndex`, `activePanel: restore.zoomedPanel`) so `.single(.cell2..cell8)` is never persisted into pending archives and resuming an interrupted session restores cleanly without schema migration.
- **Sync Decision Gate (`PadGridSyncDecision.shouldApplyResolvedLayout`)**:
  - Add optional defaulted parameter `isTemporarilyZoomedFromMultiGrid: Bool = false`.
  - While `isTemporarilyZoomedFromMultiGrid == true && !isExplicitTrigger && lastSyncKey == currentSyncKey`, returns `false` so steady-state `syncPadGridLayout` preserves temporary `1×1` zoom.
  - When `isExplicitTrigger == true` OR `lastSyncKey != currentSyncKey` (4-way rotation, Split View narrow/wide change, QuickSheet template change, or enabled period order change), returns `true` -> `TrainingEngine.applyPadGridLayout(_:)` clears `multiGridZoomRestoreState = nil` and applies the new resolved layout (no ghost zoom state).
  - **Engine Transitions (`TrainingEngine.swift` + `TrainingEngine+MultiGrid.swift`)**:
  - `togglePaneMode(for panel: PanelId)`:
    - `.dual`: unchanged (`enterSinglePane(panel)`).
    - `.multiGrid(let template)`: calls `enterMultiGridTemporaryZoom(panel, from: template)`:
      1. Resolves target slot `target = template.panelIds.contains(panel) ? panel : (template.panelIds.contains(activePanel) ? activePanel : .upper)`.
      2. Ends active node drag if any; commits/cancels text edit if `activeTextEdit?.panel != target`.
      3. `cleanupHiddenSlots(previousVisible: template.panelIds, nextVisible: [target], clearRenderedBounds: false)`.
      4. Captures `multiGridZoomRestoreState = MultiGridZoomRestoreState(template: template, windowStartIndex: multiGridWindowStartIndex, zoomedPanel: target, originPeriod: period(of: target))`.
      5. Sets `paneMode = .single(target)`, `activePanel = target`, `periodStateRevision &+= 1`.
      6. `drawingSession.reconcileVisiblePanels([target])`, and arms `target` if drawing mode is active.
    - `.single(let visiblePanel)`:
      - If `let restore = multiGridZoomRestoreState`: calls `restoreFromMultiGridTemporaryZoom(restore, currentVisiblePanel: visiblePanel)`:
        1. Capture pre-mutation state: `let preRestoreZoomedPeriod = period(of: currentVisiblePanel)`.
        2. End active node drag if any.
        3. Clear `multiGridZoomRestoreState = nil`.
        4. Compute `clampedStart = min(max(0, restore.windowStartIndex), max(0, available.count - restore.template.cellCount))` and `nextSlotPeriods = SessionPeriodPlanner.resolvedSlotPeriods(template: restore.template, availableOrder: available, windowStartIndex: clampedStart, fallbackPeriod: available.first ?? preRestoreZoomedPeriod)`.
           - **Lossless window contract**: Restore ALWAYS restores the exact pre-zoom `restore.template` and `clampedStart` (never injecting an out-of-window period into `nextSlotPeriods` or shifting `windowStartIndex`).
        5. Determine `restoredActivePanel`:
           - If `nextSlotPeriods[restore.zoomedPanel] == preRestoreZoomedPeriod` -> `restore.zoomedPanel`.
           - Else if `restore.template.panelIds.first(where: { nextSlotPeriods[$0] == preRestoreZoomedPeriod })` exists (e.g., user tapped an in-window period chip while zoomed) -> that matching panel.
           - Else (e.g., user switched to an out-of-window period while zoomed) -> `restore.zoomedPanel` (clamped to `restore.template.panelIds`).
        6. Capture `let zoomedCellPeriodChanged = (preRestoreZoomedPeriod != restore.originPeriod) || (nextSlotPeriods[restoredActivePanel] != preRestoreZoomedPeriod) || (nextSlotPeriods[currentVisiblePanel] != preRestoreZoomedPeriod)`.
        7. If `drawingSession.isTextEditingActive`, commit/cancel text edit whenever `zoomedCellPeriodChanged` or `activeTextEdit?.panel != restoredActivePanel`.
        8. Set `paneMode = .multiGrid(restore.template)` and `multiGridWindowStartIndex = clampedStart`.
        9. Update slot periods for `restore.template.panelIds` (calling `reduce(.periodComboSwitched, on: slot)` + `resetOffsetAfterAutoTracking` + `reconcileVisibleCountForCurrentPeriod` ONLY when a slot's period actually changed or the slot was newly revealed, preserving the zoomed slot's scroll offset if its period stayed unchanged).
        10. Set `activePanel = restoredActivePanel`, bump `periodStateRevision`, and call `drawingSession.reconcileVisiblePanels(restore.template.panelIds)`.
        11. Drawing cleanup/re-arm using pre-mutation delta: if `zoomedCellPeriodChanged`, call `restoreDrawingSessionAfterPeriodChangeInternal()` (clears pending drafts, selection, and node drag, then re-arms); else if `drawingSession.drawingModeActive`, call `armVisiblePanelsIfActive(tool: tool, panels: restore.template.panelIds)`.
      - Else: existing `returnToDualPane(from: visiblePanel, available: available)` unchanged.
  - **Generalizing `.single(anyPanel)`**:
    - `canSelectSinglePanePeriod`, `selectSinglePanePeriod`, `switchPeriodCombo`, `previewAllVisiblePanelStatesAfterStep`: support `.single(let visiblePanel)` for `.cell2`..`.cell8` alongside `.upper`/`.lower` (while preserving `next.upper != upperPanel.period` in `switchPeriodCombo` for `DrawingGestureSourceGuardTests`).
    - When `visiblePanel` is `.cell2`..`.cell8`, `selectSinglePanePeriod` / `switchPeriodCombo` updates ONLY `visiblePanel` directly without mutating `restore.windowStartIndex` or `.upper`/`.lower`.
    - `applySessionPeriodOrder(_:)` / `resetSessionPeriodOrderToGlobal(_:)` clear `multiGridZoomRestoreState = nil` when reconciling layout changes.
- **UI Wiring**:
  - `MultiGridChartContainer`: optional `var onToggleZoomCell: ((PanelId) -> Void)? = nil`. Renders zoom button (`arrow.up.left.and.arrow.down.right`, `multiGridZoomButton_\(slotIndex)`) next to the `[N·周期]` cell pill when `paneMode.isMultiPanel && onToggleZoomCell != nil`.
  - `SinglePanePeriodBar`: `currentPeriod` uses `engine.period(of: visiblePanel)`; `returnButtonAccessibilityLabel` is `"还原网格"` when `engine.isTemporarilyZoomedFromMultiGrid` (else `"返回双屏"`); `allowsReturnToDual` is `!isExplicitPadSingleCell || engine.isTemporarilyZoomedFromMultiGrid`.
  - `ChartPanelsContainer`: renders `.single(.upper)`, `.single(.lower)`, and `.single(anyExtraSlot)` cleanly using `zoomedSinglePanel` with frame tracking.
  - `TrainingView.handleTogglePane(for:)`: checks unfinished polyline draft (`DrawingEditRouter.hasUnfinishedDraft(engine:)`). Shows confirmation alert (`PendingDraftPeriodSwitch.Target.togglePane(panel)`) only if zooming into a different panel than `pendingAnchorPanel` or restoring into a changed period for the zoomed panel; otherwise executes immediately without dropping the draft.

### 2.2 Slice 2: User-Configurable Sub-Chart Capacity (`横/竖屏 × 1/2/3 行`)
- **Model (`Geometry/SubChartCapacityConfig.swift`)**:
  - `SubChartCapacityPreference: String, Codable, Equatable, Hashable, Sendable, CaseIterable`: `.auto`, `.zero ("0")`, `.one ("1")`, `.two ("2")`, `.three ("3")`, `.four ("4")`, with `fixedLimit: Int?` (`nil` for `.auto`, `0...4` otherwise) and `displayTitle: String`.
  - `SubChartGridRowBucket: Int, CaseIterable, Codable, Equatable, Hashable, Sendable`: `.oneRow = 1`, `.twoRows = 2`, `.threeRows = 3`, with `displayTitle` (`"1 行"`, `"2 行"`, `"3 行"`) and `static func from(paneMode: PaneDisplayMode, dualPaneAxis: DualPaneLayoutAxis) -> SubChartGridRowBucket`:
    - `.single` -> `.oneRow`
    - `.dual` -> `dualPaneAxis == .horizontal ? .oneRow : .twoRows`
    - `.multiGrid(let template)` -> `template.rows >= 3 ? .threeRows : (template.rows == 2 ? .twoRows : .oneRow)`
  - `PadSubChartCapacityConfig: Codable, Equatable, Hashable, Sendable`:
    - 6 fields: `portrait1Row`, `portrait2Rows`, `portrait3Rows`, `landscape1Row`, `landscape2Rows`, `landscape3Rows` (all default `.auto`).
    - `preference(for orientation: SubChartCapacityPolicy.ScreenOrientation, rows: SubChartGridRowBucket) -> SubChartCapacityPreference`
    - `mutating func setPreference(_ preference: SubChartCapacityPreference, for orientation: SubChartCapacityPolicy.ScreenOrientation, rows: SubChartGridRowBucket)`
    - Tolerant `init(from:)` (`decodeIfPresent(String.self, ...)` + `SubChartCapacityPreference(rawValue:)` -> `.auto` fallback) + `encodeJSONString()` + `decodeTolerant(from:)`.
- **Policy (`SubChartCapacityPolicy.swift`)**:
  - Extend `maxVisibleSubCharts` with defaulted parameters `customConfig: PadSubChartCapacityConfig = .default, dualPaneAxis: DualPaneLayoutAxis? = nil`.
  - `.compactPhone`: ignores `customConfig` completely (iPhone 100% zero regression).
  - `.largeTabletOrDesktop`:
    - Determine `effectiveAxis = dualPaneAxis ?? (orientation == .landscape ? .horizontal : .vertical)`.
    - Determine `bucket = SubChartGridRowBucket.from(paneMode: paneMode, dualPaneAxis: effectiveAxis)`.
    - If `let fixed = customConfig.preference(for: orientation, rows: bucket).fixedLimit`, return `min(max(fixed, 0), fullCapacityMax)`.
    - Otherwise (`.auto`), call `maxLargeTabletSubCharts(paneMode: paneMode, panelHeight: panelHeight)` unchanged.
- **Persistence & Plumbing**:
  - `AppSettings`: `public var padSubChartCapacityConfig: PadSubChartCapacityConfig` (default `.default`).
  - `SettingsDAOImpl`: key `"pad_sub_chart_capacity_config"`, tolerant load via `PadSubChartCapacityConfig.decodeTolerant(from:)`, save via `saveDefaultableJSONSetting`, clear in `repairAllToDefaults`.
  - `TrainingEngine`: `public var padSubChartCapacityConfig: PadSubChartCapacityConfig = .default` (transient runtime mirror from settings; not persisted in `SessionPeriodPaneState` so global/quick-sheet changes apply immediately on resume too).
  - `TrainingSessionCoordinator+Epochs.swift` (`seedChartIndicatorConfig(on:)`): explicitly seed `engine.padSubChartCapacityConfig = settings.settings.padSubChartCapacityConfig` so all 4 engine creation paths (fresh normal, resumed normal, replay, and review) receive persisted capacities immediately on launch/resume.
  - `TrainingView.swift`: sync `engine.padSubChartCapacityConfig` on `onAppear` and `onChange(of: settings.padSubChartCapacityConfig)`.
  - `ChartContainerView`: observes `engine.padSubChartCapacityConfig` and passes `customConfig` + `dualPaneAxis` to `SubChartCapacityPolicy.maxVisibleSubCharts(...)`.
  - `RenderStateBuilder`: fallback `capacityLimit` passes `customConfig: engine.padSubChartCapacityConfig`.
- **UI (`UI/PadSubChartCapacitySettingsSection.swift`, `SettingsPeriodPaneView.swift`, `TrainingPeriodQuickSheet.swift`)**:
  - iPad-only (`deviceFamily == .padOrDesktop`) section exposing the 6 pickers (`竖屏 1/2/3 行`, `横屏 1/2/3 行`), each offering `自动 / 0 / 1 / 2 / 3 / 4`.
  - Both `SettingsPeriodPaneView` and `TrainingPeriodQuickSheet` persist edits to `SettingsStore` and `TrainingPeriodQuickSheet` immediately updates `engine.padSubChartCapacityConfig` via callback.

### 2.3 Slice 3: Multi-Grid Drawing Snap Loupe (`DrawingLoupeGeometry+MultiGrid.swift`)
- **Pure Geometry Function**:
  `DrawingLoupeLayout.multiGridLoupeFrame(template:sourcePanel:containerBounds:fingerPointInPanel:sourcePanelFrame:handedness:topSafeInset:previousCorner:horizontalLeadingInset:horizontalTrailingInset:dividerThickness:) -> (frame: CGRect, corner: LoupeCorner?)`
- **Rules**:
  - Validate finite positive `containerBounds`, finite non-negative insets/divider, `sourcePanel.slotIndex < template.cellCount`, and valid positive `safeBounds` (`width = containerBounds.width - leading - trailing`, `height = containerBounds.height`). Else return `(.zero, nil)`.
  - `sourceRow = sourcePanel.slotIndex / template.columns`, `sourceCol = sourcePanel.slotIndex % template.columns`.
  - **Landscape (`safeBounds.width > safeBounds.height`, keyed by `template.columns`)**:
    - `1` col (`1×1`, `2×1`): delegate to `singlePaneLoupeFrame(panelFrame: safeBounds, fingerPointInPanel: fingerInSafeBounds, topSafeInset: topSafeInset, previousCorner: previousCorner)` -> `1/3` width, full height (with `20pt` hysteresis).
    - `2` cols (`1×2`, `2×2`, `3×2`): `targetCol = (sourceCol == 0) ? 1 : 0`; `bandW = (safeBounds.width - divider) / 2.0`; band frame `(safeBounds.minX + targetCol * (bandW + divider), safeBounds.minY, bandW, safeBounds.height)` inset by `horizontalInset` (`6pt`) on all sides -> opposite `1/2` screen width, full height.
    - `3` cols (`2×3`, `3×3`):
      - `sourceCol == 0` -> `targetCol = 1` (center col)
      - `sourceCol == 2` -> `targetCol = 1` (center col)
      - `sourceCol == 1` -> `(handedness == .rightHanded) ? 0 : 2` (right-handed -> leftmost; left-handed -> rightmost)
      - `bandW = (safeBounds.width - 2 * divider) / 3.0`; band frame `(safeBounds.minX + targetCol * (bandW + divider), safeBounds.minY, bandW, safeBounds.height)` inset by `horizontalInset` (`6pt`) -> `1/3` screen width, full height.
  - **Portrait (`safeBounds.width <= safeBounds.height`, keyed by `template.rows`, IGNORES `handedness`)**:
    - `1` row (`1×1`, `1×2`): delegate to `singlePaneLoupeFrame(panelFrame: safeBounds, fingerPointInPanel: fingerInSafeBounds, topSafeInset: topSafeInset, previousCorner: previousCorner)` -> `1/3` height, full width (with `20pt` hysteresis).
    - `2` rows (`2×1`, `2×2`, `2×3`): `targetRow = (sourceRow == 0) ? 1 : 0`; `bandH = (safeBounds.height - divider) / 2.0`; band frame `(safeBounds.minX, safeBounds.minY + targetRow * (bandH + divider), safeBounds.width, bandH)` inset by `horizontalInset` (`6pt`) -> opposite `1/2` screen height, full width.
    - `3` rows (`3×2`, `3×3`):
      - `sourceRow == 2` (bottom) -> `targetRow = 1` (center)
      - `sourceRow == 1` (center) -> `targetRow = 0` (top)
      - `sourceRow == 0` (top) -> `targetRow = 1` (center)
      - `bandH = (safeBounds.height - 2 * divider) / 3.0`; band frame `(safeBounds.minX, safeBounds.minY + targetRow * (bandH + divider), safeBounds.width, bandH)` inset by `horizontalInset` (`6pt`) -> `1/3` screen height, full width.
- **Host Integration (`DrawingLoupeView.swift` & `ChartPanelsContainer`)**:
  - Pass `multiGridPanelFrames`, `singleZoomedPanelFrame`, and `landscapeHandedness` into `DrawingLoupeHostView`.
  - Generalize `.single(visiblePanel)` in `DrawingLoupeHostView.Coordinator` to resolve frames for `.cell2`..`.cell8` via `singleZoomedPanelFrame`.
  - Wire `.multiGrid(template)` to `DrawingLoupeLayout.multiGridLoupeFrame(...)`.

### 2.4 Slice 4: Multi-Grid Vertical Period Swipe Animations & Feel Integration
- **Pure Layout (`ChartEngine/PeriodSwipeMultiGridLayout.swift`)**:
  - Defines `PeriodConveyorMultiGridSlotFrame`, `PeriodConveyorMultiGridStripSpec`, `PeriodConveyorMultiGridBounceSpec`, and pure `PeriodSwipeMultiGridLayout.makeStripSpec(...)` / `makeBounceSpec(...)`.
  - Supports every `MultiGridTemplate` using exact `rows × cols` layout (`dividerThickness = 1pt`) over `pageSize`.
  - Discrete switch stacks outgoing and incoming full-page grids vertically (`stripSize = (W, 2*H)`).
  - Bounce uses `PeriodSwipeTransitionLayout.boundaryBounceDistance(...)` and `animationProfile.bounceDuration`.
- **Unified Preview Snapshot Plumbing (`TrainingEngine+MultiGrid.swift`, `RenderStateBuilder.swift`, `ChartContainerView.swift`)**:
  - Add `TrainingEngine.previewAllVisiblePanelStatesAfterStep(_ direction: PeriodDirection) -> [PanelId: PanelViewState]?` covering `.dual`, `.single(anyPanel)` (including `.cell2..cell8`), and `.multiGrid(template)` using `SessionPeriodPlanner.stepMultiGrid(...)` (zero side effects). Keep `previewPanelStatesAfterStep(_:)` as a thin wrapper for `.dual` / `.single(.upper|.lower)` source compatibility.
  - Extend `RenderBuildOptions` in `RenderStateBuilder.swift` with `var previewSlotPeriods: [PanelId: Period]? = nil`, and extend `visibleDrawingsWithLayers(...)` with `slotPeriodOverrides: [PanelId: Period]? = nil` (deriving `targetPanelPeriod` and `otherVisiblePeriods` from `slotPeriodOverrides?[slot]` when present, preserving `upperPeriodOverride`/`lowerPeriodOverride` compatibility).
  - Update `ChartContainerView.Coordinator.registerPreviewSnapshotProvider` to call `engine.previewAllVisiblePanelStatesAfterStep(direction)`, look up `targetPanelState = previewMap[self.panel]`, and pass `previewSlotPeriods: previewMap.mapValues(\.period)` into `RenderStateBuilder.make(...)`.
- **Host Rendering Contract (`PeriodConveyorHostView` in `PeriodSwipeTransitionController.swift`)**:
  - Expose `internal private(set) var activeMultiGridStripSpec: PeriodConveyorMultiGridStripSpec?` and `internal private(set) var activeMultiGridBounceSpec: PeriodConveyorMultiGridBounceSpec?` (also mirrored on `PeriodSwipeTransitionController`), cleared in `replaceActiveStripAtomically`, `cancelAnimation()`, `cancelTransition()`, and `completeTransition(forToken:)`.
  - `playMultiGrid(spec:swipe:outgoingCompositeImage:outgoingImages:incomingImages:velocityY:token:onComplete:)`:
    - Builds `outgoing` page `UIView` (single full-page `UIImageView` when `outgoingCompositeImage != nil` for mid-flight interruption; otherwise `buildMultiGridPageView(slots:dividerFrames:pageSize:images:)`).
    - Builds `incoming` page `UIView` via `buildMultiGridPageView(...)`.
    - When `spec.animationProfile.parallax != nil`, routes to `runParallaxCompositeAnimation(...)` with full-page `outgoing` and `incoming` views (dim scrim, hairline, shadow, cubic-bezier timing).
    - Otherwise mounts both pages inside a `stripSize` container at `startOriginY`, calls `replaceActiveStripAtomically(with: strip, multiGridStripSpec: spec)`, and drives `commitSlideAnimation(...)` (`cubicBezier` or `spring`).
  - `mountInteractiveMultiGridStrip(spec:outgoingImages:incomingImages:) -> Bool`: mounts rigid two-page strip for `interactiveDrag` translation tracking.
  - `mountInteractiveMultiGridBoundaryBackdrop(spec:images:) -> Bool`: mounts opaque single-page backdrop for boundary rubber-banding in `interactiveDrag`.
  - `playMultiGridBoundaryBounce(spec:images:token:onComplete:)`: renders single-page multi-grid content inside `attachBounceBackdrop(...)` for discrete boundary bounce.
- **Controller Wiring (`PeriodSwipeTransitionController.swift` & `PeriodSwipeTransitionLayout.swift`)**:
  - Fix `.single(.cell2..cell8)` height resolution (`makeStripSpec` / `makeBoundaryBounceSpec` / `performAnimatedSwitch` / `performBoundaryBounce`) and period-change detection (`engine.paneMode.visiblePanels.map { engine.period(of: $0) }`).
  - Implement `.multiGrid(let template)` branches in `performAnimatedSwitch` (calling `performMultiGridSwitch`, capturing `hostView.capturePresentedSnapshot(in: hostView.bounds)` as `outgoingCompositeImage` on mid-flight interruption), `performBoundaryBounce` (calling `performMultiGridBoundaryBounce`), `capturePreviewSnapshots`, `mountInteractiveStepStrip`, `mountInteractiveBoundaryStrip`, and `resolvedDragContainerHeight`.
  - Support all 6 `PeriodSwipePreset`s (`baseline`, `wenhuaReplica`, `wenhuaSteady`, `dampedSpring`, `interactiveDrag`, `parallaxLayered`), all 3 `PeriodSwipeSpeedScale`s (`1.0x`, `1.35x`, `1.7x`), unified haptics, boundary bounce, and mid-flight interruption composite capture.

### 2.5 Slice 5: 9-Pane (`3×3`) Performance Governance & Cross-Cell Shield Hardening
- **Per-Slot `@Observable` Isolation (`TrainingEngine.swift`, `TrainingEngine+MultiGrid.swift`)**:
  - Wrap `.cell2`..`.cell8` in individual `@Observable final class ObservablePanelSlot { var state: PanelViewState? }` stored in `@ObservationIgnored private let extraPanelSlots: [PanelId: ObservablePanelSlot]`.
  - `ChartContainerView.Coordinator.registerObservationDependencies` reads ONLY `_ = engine.panelState(for: panel).revision` (removing unconditional `_ = engine.upperPanel.revision` / `_ = engine.lowerPanel.revision`), plus `_ = engine.drawingsRevision` and `_ = engine.padSubChartCapacityConfig`.
  - Result: 120Hz pan/pinch/deceleration on one `3×3` cell invalidates ONLY that cell.
- **Render Input Memoization (`ChartContainerView.swift`)**:
  - `RenderInputFingerprint: Equatable` captures all inputs to `RenderStateBuilder.make` for `self.panel` (including `crosshairPoint`, `syncedCrosshair`, `drawingsRevision`, `drawingSession` visual state for `self.panel`, indicator config/cycle, bounds, skin, sub-chart capacity).
  - Bypasses memoization when `drawingSession.nodeDragOwner?.panel == panel` or `drawingSession.activeTextEdit?.panel == panel` or `view.renderState.visibleCandles.isEmpty`.
  - Increments `renderBuildCountForTesting` only on actual `RenderStateBuilder.make` execution.
- **Cross-Cell Drawing Shield Hardening**:
  - `DrawingShieldGeometry`: handle `.single(.cell2..cell8)` in `resolveStyleShields` and `resolveTextInputShields` via an optional `singleZoomedFrame: CGRect? = nil` parameter (backward-compatible with existing 5-arg callers).
  - `DrawingSession`: add `isDraftSwitchAlertShieldActive: Bool` checked by `isPointShielded(_:on:)` so taps cannot bleed through while the unfinished-draft period-switch alert is active.
  - `TrainingView`: sync `isDraftSwitchAlertShieldActive` with `pendingDraftPeriodSwitch != nil`, call `syncPanelShields()` on `paneMode` transitions, and clear draft alert shield in `onDisappear`.
  - `ChartPanelsContainer`: re-evaluate `refreshShields()` when `suppressStylePanelForLoupe` toggles, track `singleZoomedPanelChartFrame`, and clear stale frames on `paneMode` changes.

---

## 3. Risks & Mitigations
1. **Static source-guard regressions**: Existing tests assert literal substrings in `TrainingView.swift`, `ChartContainerView.swift`, `DrawingSession.swift`, `DrawingShieldGeometry.swift`, and `TrainingEngine.swift`. *Mitigation*: keep all anchored signatures/tokens intact and run `swift test` after every slice.
2. **SwiftUI type-check timeout in `TrainingView.swift`**: *Mitigation*: decompose new modifiers/views into small `@ViewBuilder` helpers and separate files (`PadSubChartCapacitySettingsSection.swift`, `DrawingLoupeGeometry+MultiGrid.swift`, `PeriodSwipeMultiGridLayout.swift`).
3. **Catalyst UIKit baseline drift**: *Mitigation*: regenerate `.github/scripts/catalyst-uikit-baseline.txt` via `uikit-expected-tests.py` and verify `catalyst-gate.test.sh` before `catalyst-gate.sh`.
