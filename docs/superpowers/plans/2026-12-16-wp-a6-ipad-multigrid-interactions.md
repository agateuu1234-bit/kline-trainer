# WP-A6 (`D2b-2`) Implementation Plan: iPad Multi-Grid Interactions, Custom Sub-Chart Capacity, Smart Snap Loupe, Period Swipe Feel & 9-Pane Perf/Shield Hardening

- **Authoritative Spec**: `docs/superpowers/specs/2026-12-16-wp-a6-ipad-multigrid-interactions-design.md` (v2, L2 Spec Review `PASS`)
- **Branch**: `feat/wp-a6-ipad-multigrid-interactions` (branched from `origin/main @ 9ebd5af8`)
- **OS Target & Governance**: `IPHONEOS_DEPLOYMENT_TARGET = 17.6`, `ios/Contracts/Sources/` **0 compiler warnings**, Swift 6 `Sendable` discipline, Superpowers TDD, `engineering-quality`.
- **Hard Red Lines (DO NOT MODIFY)**:
  - `backend/**`
  - `CONTRACT_VERSION` (`ios/Contracts/Sources/KlineTrainerContracts/Models/Models.swift:7`)
  - `docs/governance/m01-schema-versioning-contract.md`
  - `ios/Contracts/Tests/KlineTrainerContractsTests/ModelsTests.swift` (NO edits whatsoever)
  - `ios/Contracts/Tests/KlineTrainerContractsTests/RenderStateBuilderTests.swift` (NO edits whatsoever)
  - NO `2×4`, `3×4`, or `> 9` templates.
  - NO unguarded iOS 18+ APIs (`IPHONEOS_DEPLOYMENT_TARGET = 17.6`).
  - Preserve existing static source guards (`DrawingTapHitShieldTests.swift`, `DrawingGestureSourceGuardTests.swift`, `TrainingViewShellSourceGuardTests.swift`).

---

## Task Dependency & Execution Order

1. **Task 1 — Core Models, Persistence & Sub-Chart Capacity Policy (Host-Pure)**:
   - Create `Models/MultiGridZoomState.swift`, `Geometry/SubChartCapacityConfig.swift`.
   - Modify `Models/MultiGridLayoutConfig.swift`, `Geometry/SubChartCapacityPolicy.swift`, `AppSettings.swift`, `Internal/SettingsDAOImpl.swift`.
   - Tests: `MultiGridZoomStateTests.swift` (model/sync decision), `PadSubChartCapacityTests.swift`, `PadSubChartCapacityPersistenceTests.swift`.
2. **Task 2 — Engine Zoom/Restore, Preview Generalization & Per-Slot Observation Isolation (Host-Pure)**:
   - Modify `TrainingEngine.swift`, `TrainingEngine+MultiGrid.swift`, `TrainingSessionCoordinator+Epochs.swift`.
   - Tests: expand `MultiGridZoomStateTests.swift` (engine zoom/restore, period switch while zoomed, persistence normalization, boundary convergence, 2-pane zero regression).
3. **Task 3 — Multi-Grid Drawing Snap Loupe Geometry & Host Integration**:
   - Create `Drawing/DrawingLoupeGeometry+MultiGrid.swift`.
   - Modify `Render/DrawingLoupeView.swift`.
   - Tests: `DrawingLoupeMultiGridTests.swift` (all landscape column & portrait row × handedness combinations, fail-closed edge cases).
4. **Task 4 — Multi-Grid Period Swipe Layout, Previews & Controller/Host Execution**:
   - Create `ChartEngine/PeriodSwipeMultiGridLayout.swift`.
   - Modify `ChartEngine/PeriodSwipeTransitionLayout.swift`, `Render/RenderStateBuilder.swift`, `Render/RenderStateBuilder+DrawingAssembly.swift`, `UI/PeriodSwipeTransitionController.swift`.
   - Tests: `PeriodSwipeMultiGridLayoutTests.swift`, `PeriodSwipeMultiGridUIKitTests.swift`.
5. **Task 5 — Settings/QuickSheet UI, Multi-Grid Zoom UI, 9-Pane Memoization & Cross-Cell Shield Hardening**:
   - Create `UI/PadSubChartCapacitySettingsSection.swift`.
   - Modify `UI/SettingsPeriodPaneView.swift`, `UI/TrainingPeriodQuickSheet.swift`, `UI/MultiGridChartContainer.swift`, `UI/SinglePanePeriodBar.swift`, `Drawing/DrawingSession.swift`, `Drawing/DrawingShieldGeometry.swift`, `Render/ChartContainerView.swift`, `UI/TrainingView.swift`.
   - Tests: `MultiGridPerfAndShieldUIKitTests.swift`.
6. **Task 6 — Verification, Catalyst Baseline Sync, Quality Check & L2 Pre-PR Review**:
   - `swift test --package-path ios/Contracts --disable-sandbox`
   - Sync `.github/scripts/catalyst-uikit-baseline.txt` via `uikit-expected-tests.py`, run `catalyst-gate.test.sh`, run Mac Catalyst `xcodebuild test` + `catalyst-gate.sh`
   - Run `scripts/quality-check.sh --incremental --swift --base origin/main --enforce-mode lint`
   - Run iOS / iPadOS Simulator `xcodebuild build` (package + app, 0 warnings)
   - L2 Pre-PR Review (`PASS`), record state doc, push branch & open PR with Chinese real-device checklist.

---

## Task 1: Core Models, Persistence & Sub-Chart Capacity Policy

### Files
- Create: `ios/Contracts/Sources/KlineTrainerContracts/Models/MultiGridZoomState.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Models/MultiGridLayoutConfig.swift`
- Create: `ios/Contracts/Sources/KlineTrainerContracts/Geometry/SubChartCapacityConfig.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Geometry/SubChartCapacityPolicy.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/AppSettings.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerPersistence/Internal/SettingsDAOImpl.swift`
- Create: `ios/Contracts/Tests/KlineTrainerContractsTests/Models/MultiGridZoomStateTests.swift`
- Create: `ios/Contracts/Tests/KlineTrainerContractsTests/Geometry/PadSubChartCapacityTests.swift`
- Create: `ios/Contracts/Tests/KlineTrainerPersistenceTests/PadSubChartCapacityPersistenceTests.swift`

### Steps & Verification
1. `MultiGridZoomRestoreState`: Equatable, Sendable struct holding `template: MultiGridTemplate`, `windowStartIndex: Int`, `zoomedPanel: PanelId`, `originPeriod: Period`.
2. `PadGridSyncDecision.shouldApplyResolvedLayout`: add `isTemporarilyZoomedFromMultiGrid: Bool = false` (backward-compatible default). When `true` and `!isExplicitTrigger` and `lastSyncKey == currentSyncKey`, return `false`. When `isExplicitTrigger` or `lastSyncKey != currentSyncKey`, return `true`.
3. `SubChartCapacityConfig.swift`: define `SubChartCapacityPreference` (`auto`, `zero`, `one`, `two`, `three`, `four`), `SubChartGridRowBucket` (`oneRow`, `twoRows`, `threeRows` + `from(paneMode:dualPaneAxis:)`), and `PadSubChartCapacityConfig` (6 independent properties, tolerant `init(from:)`, `encodeJSONString()`, `decodeTolerant(from:)`).
4. `SubChartCapacityPolicy.swift`: add defaulted `customConfig: PadSubChartCapacityConfig = .default, dualPaneAxis: DualPaneLayoutAxis? = nil`. Keep `.compactPhone` untouched; on `.largeTabletOrDesktop`, return `fixedLimit` if non-nil, else delegate to `maxLargeTabletSubCharts`.
5. `AppSettings.swift` & `SettingsDAOImpl.swift`: wire `padSubChartCapacityConfig` (`keyPadSubChartCapacityConfig = "pad_sub_chart_capacity_config"`), tolerant decode, `saveDefaultableJSONSetting`, `repairAllToDefaults`.
6. Verify with `swift test --package-path ios/Contracts --disable-sandbox --filter "MultiGridZoomStateTests|PadSubChartCapacity"`.

---

## Task 2: Engine Zoom/Restore, Unified Preview & Per-Slot Observation Isolation

### Files
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingEngine.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingEngine+MultiGrid.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator+Epochs.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Models/MultiGridZoomStateTests.swift`

### Steps & Verification
1. Replace `@Observable` dictionary `var extraPanelStates: [PanelId: PanelViewState]` with `@ObservationIgnored private let extraPanelSlots: [PanelId: ObservablePanelSlot]` where `ObservablePanelSlot` is an `@Observable final class` holding `var state: PanelViewState?` for `.cell2`..`.cell8`. Update `panelState(for:)`, `allSlotIdsWithStates`, init, and mutators (`setPanelState`) so mutating one cell only notifies that cell's SwiftUI observer.
2. Add `public private(set) var multiGridZoomRestoreState: MultiGridZoomRestoreState? = nil`, `public var isTemporarilyZoomedFromMultiGrid: Bool`, and `public var padSubChartCapacityConfig: PadSubChartCapacityConfig = .default`.
3. Update `sessionPeriodPaneState` getter so while `multiGridZoomRestoreState != nil`, it serializes `.multiGrid(restore.template)`, `multiGridWindowStartIndex: restore.windowStartIndex`, and `activePanel: restore.zoomedPanel`.
4. Implement `enterMultiGridTemporaryZoom(_:from:)` and `restoreFromMultiGridTemporaryZoom(_:currentVisiblePanel:)` in `TrainingEngine+MultiGrid.swift` per Spec §2.1 (pre-mutation `preRestoreZoomedPeriod`, lossless `windowStartIndex` clamp, `restoredActivePanel` priority, pre-mutation `zoomedCellPeriodChanged` check for drawing cleanup vs re-arm).
5. Update `togglePaneMode(for:)` to route `.multiGrid` -> `enterMultiGridTemporaryZoom` and zoomed `.single` -> `restoreFromMultiGridTemporaryZoom`, leaving `.dual` and non-zoomed `.single` 100% unchanged.
6. Clear `multiGridZoomRestoreState = nil` in `applyPadGridLayout(_:)`, `applySessionPeriodOrder(_:)`, and `resetSessionPeriodOrderToGlobal(_:)`.
7. Generalize `canSelectSinglePanePeriod`, `selectSinglePanePeriod`, `canSwitchPeriodCombo`, and `switchPeriodCombo` for `.single(.cell2..cell8)` (using `previewAllVisiblePanelStatesAfterStep(direction) != nil` in `canSwitchPeriodCombo` for non-multiGrid modes, while keeping `next.upper != upperPanel.period` intact in `switchPeriodCombo` for `DrawingGestureSourceGuardTests`).
8. Add `previewAllVisiblePanelStatesAfterStep(_ direction: PeriodDirection) -> [PanelId: PanelViewState]?` covering `.dual`, `.single(anyPanel)`, and `.multiGrid(template)`. Keep `previewPanelStatesAfterStep(_:)` as a backward-compatible wrapper for `.dual`/`.single(.upper|.lower)`.
9. Seed `engine.padSubChartCapacityConfig = settings.settings.padSubChartCapacityConfig` inside `TrainingSessionCoordinator.seedChartIndicatorConfig(on:)`.
10. Verify with `swift test --package-path ios/Contracts --disable-sandbox --filter "MultiGridZoomStateTests|TrainingEngine|DrawingGestureSourceGuardTests"` (explicitly testing `.cell2..cell8` `canSwitchPeriodCombo`, `selectSinglePanePeriod`, `switchPeriodCombo`, and draft-pending extra-slot boundary checks).

---

## Task 3: Multi-Grid Drawing Snap Loupe Geometry & Host Integration

### Files
- Create: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingLoupeGeometry+MultiGrid.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/DrawingLoupeView.swift`
- Create: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingLoupeMultiGridTests.swift`

### Steps & Verification
1. Implement `DrawingLoupeLayout.multiGridLoupeFrame(...)` in `DrawingLoupeGeometry+MultiGrid.swift` covering all landscape column counts (`1`, `2`, `3` with center-col handedness dodging) and portrait row counts (`1`, `2`, `3` ignoring handedness), failing closed on invalid inputs.
2. Update `DrawingLoupeHostView` & `Coordinator` (`DrawingLoupeView.swift`) to accept defaulted `multiGridPanelFrames`, `singleZoomedPanelFrame`, `landscapeHandedness`; handle `.single(.cell2..cell8)` via `singleZoomedPanelFrame` and `.multiGrid(template)` via `multiGridLoupeFrame(...)` (translating `focalPointInPanel` into `safeBounds` for 1-col / 1-row dodging).
3. Verify with `swift test --package-path ios/Contracts --disable-sandbox --filter "DrawingLoupe"`.

---

## Task 4: Multi-Grid Period Swipe Layout, Previews & Controller/Host Execution

### Files
- Create: `ios/Contracts/Sources/KlineTrainerContracts/ChartEngine/PeriodSwipeMultiGridLayout.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/ChartEngine/PeriodSwipeTransitionLayout.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/RenderStateBuilder.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/RenderStateBuilder+DrawingAssembly.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/PeriodSwipeTransitionController.swift`
- Create: `ios/Contracts/Tests/KlineTrainerContractsTests/ChartEngine/PeriodSwipeMultiGridLayoutTests.swift`
- Create: `ios/Contracts/Tests/KlineTrainerContractsTests/UI/PeriodSwipeMultiGridUIKitTests.swift`

### Steps & Verification
1. Create `PeriodSwipeMultiGridLayout.swift` (`PeriodConveyorMultiGridSlotFrame`, `PeriodConveyorMultiGridStripSpec`, `PeriodConveyorMultiGridBounceSpec`, `makeStripSpec`, `makeBounceSpec`) supporting all 7 `MultiGridTemplate`s across all `PeriodSwipeAnimationProfile`s.
2. Fix `.single(.cell2..cell8)` in `PeriodSwipeTransitionLayout.swift` (and `PeriodSwipeTransitionController.swift`) to resolve panel height safely.
3. Update `RenderStateBuilder.swift` and `RenderStateBuilder+DrawingAssembly.swift`:
   - Extend `RenderBuildOptions` with `previewSlotPeriods: [PanelId: Period]? = nil` and `visibleDrawingsWithLayers` with `slotPeriodOverrides: [PanelId: Period]? = nil`.
   - Update `RenderStateBuilder.make` fallback `capacityLimit` (when `options.maxVisibleSubCharts == nil`) to pass `customConfig: engine.padSubChartCapacityConfig` (and infer `dualPaneAxis` from `orientation == .landscape ? .horizontal : .vertical`) into `SubChartCapacityPolicy.maxVisibleSubCharts(...)`.
4. Extend `PeriodConveyorHostView` with `activeMultiGridStripSpec`, `activeMultiGridBounceSpec`, `playMultiGrid`, `mountInteractiveMultiGridStrip`, `mountInteractiveMultiGridBoundaryBackdrop`, `playMultiGridBoundaryBounce`, and clean teardown in `replaceActiveStripAtomically` / `cancelAnimation`. Also mirror `activeMultiGridStripSpec` and `activeMultiGridBounceSpec` on `PeriodSwipeTransitionController`, and clear them in `cancelTransition()`, `completeTransition(forToken:)`, and `performAnimatedSwitch`/`performBoundaryBounce` state resets (with post-commit/post-bounce/post-cancel `nil` assertions).
5. Wire `.multiGrid(template)` in `PeriodSwipeTransitionController` (`performAnimatedSwitch`, `performBoundaryBounce`, `capturePreviewSnapshots`, `mountInteractiveStepStrip`, `mountInteractiveBoundaryStrip`, `resolvedDragContainerHeight`, mid-flight interruption composite capture via `capturePresentedSnapshot`, and visible-period change detection), AND fix `PeriodSwipeTransitionController.canStep(direction:engine:)` `.single(let visible)` branch to read `engine.period(of: visible)` (instead of ternary `upper`/`lower`).
6. Verify layout tests with `swift test --package-path ios/Contracts --disable-sandbox --filter "PeriodSwipeMultiGridLayoutTests"`, and mandate UIKit scenarios in `PeriodSwipeMultiGridUIKitTests` (tested in Task 6 Catalyst gate & `xcodebuild test`): discrete commit & boundary bounce on `2×2`/`2×3`/`3×2`/`3×3` across all 6 `PeriodSwipePreset`s and 3 `PeriodSwipeSpeedScale`s (`1.0x`/`1.35x`/`1.7x`), `interactiveDrag` step/cancel/boundary rubber-band, mid-flight interruption chaining, commit/boundary haptics, zoomed `.single(.cell4)` vertical swipe, and horizontal inertia isolation.

---

## Task 5: Settings/QuickSheet UI, Zoom Buttons, 9-Pane Memoization & Shield Hardening

### Files
- Create: `ios/Contracts/Sources/KlineTrainerContracts/UI/PadSubChartCapacitySettingsSection.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsPeriodPaneView.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingPeriodQuickSheet.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/MultiGridChartContainer.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/SinglePanePeriodBar.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingSession.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingShieldGeometry.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/ChartContainerView.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingView.swift`
- Create: `ios/Contracts/Tests/KlineTrainerContractsTests/Render/MultiGridPerfAndShieldUIKitTests.swift`

### Steps & Verification
1. Build `PadSubChartCapacitySettingsSection` (iPad-only 6-group `横/竖屏 × 1/2/3 行` pickers for `自动 / 0 / 1 / 2 / 3 / 4`):
   - Mount in `SettingsPeriodPaneView` (persisting via `settings.update { $0.padSubChartCapacityConfig = newValue }`).
   - Mount in `TrainingPeriodQuickSheet` with defaulted parameters `subChartCapacityConfig: PadSubChartCapacityConfig = .default` and `onSubChartCapacityConfigChanged: ((PadSubChartCapacityConfig) -> Void)? = nil` (plus local `@State` synced on change) so QuickSheet updates `engine.padSubChartCapacityConfig` immediately AND `TrainingView` persists it globally via `lifecycle.coordinator.settings.update { $0.padSubChartCapacityConfig = newConfig }` (and wires `resetToGlobal` or global persistence cleanly).
2. Add `onToggleZoomCell` button to `MultiGridChartContainer` and `returnButtonAccessibilityLabel` to `SinglePanePeriodBar` (`"还原网格"` when `engine.isTemporarilyZoomedFromMultiGrid`, else `"返回双屏"`). Fix `SinglePanePeriodBar` in `ChartPanelsContainer` to pass `currentPeriod: engine.period(of: visiblePanel)` instead of `visiblePanel == .upper ? ... : ...`, and set `allowsReturnToDual: !isExplicitPadSingleCell || engine.isTemporarilyZoomedFromMultiGrid`.
3. Add `isDraftSwitchAlertShieldActive` to `DrawingSession` (preserving `switch shield[key]` and `switch textInputShieldStates[key]` and `rect.contains(point)` literals for `DrawingTapHitShieldTests`).
4. Generalize `DrawingShieldGeometry.resolveStyleShields` & `resolveTextInputShields` for `.single(.cell2..cell8)` via defaulted `singleZoomedFrame: CGRect? = nil`.
5. Update `ChartContainerView.Coordinator`:
   - `registerObservationDependencies`: read only `engine.panelState(for: panel).revision` (not both `upperPanel` & `lowerPanel`), plus `drawingsRevision` & `padSubChartCapacityConfig`.
   - `rebuildRenderState`: add `RenderInputFingerprint` memoization (bypassed on live node drag, live text edit, or empty candles) + `renderBuildCountForTesting` counter.
   - `currentMaxVisibleSubCharts`: pass `customConfig: engine.padSubChartCapacityConfig, dualPaneAxis: dualPaneAxis`.
   - `registerPreviewSnapshotProvider`: use `previewAllVisiblePanelStatesAfterStep(direction)` and `previewSlotPeriods`.
6. Update `ChartPanelsContainer` & `TrainingView`:
   - In `ChartPanelsContainer.body`, replace `case .single: EmptyView()` with rendering `zoomedSinglePanel?(visiblePanel)` (fallback `EmptyView()`) using `SingleZoomedPanelFrameKey` / `singleZoomedPanelChartFrame: CGRect?` (keeping `upperPanelWithFrameTracking` and `lowerPanelWithFrameTracking` untouched for `DrawingTapHitShieldTests`), and pass `singleZoomedPanelFrame`, `multiGridPanelFrames`, and `landscapeHandedness` to `DrawingLoupeHostView`.
   - In `TrainingView.syncPadGridLayout`, pass `isTemporarilyZoomedFromMultiGrid: engine.isTemporarilyZoomedFromMultiGrid` into `PadGridSyncDecision.shouldApplyResolvedLayout(...)`, and call `syncPanelShields()` on `engine.paneMode` change.
   - In `TrainingView.handleTogglePane(for:)`, implement Spec §2.1 draft-safe zoom/restore: extend `PendingDraftPeriodSwitch.Target` with `.togglePane(PanelId)`; when `DrawingEditRouter.hasUnfinishedDraft(engine:)` is true and either (a) zooming from `.multiGrid` into `panel != pendingAnchorPanel` or (b) restoring from zoomed `.single(visiblePanel)` where the restored slot period for `visiblePanel` differs from `engine.period(of: visiblePanel)`, present the 3-option confirmation alert (`pendingDraftPeriodSwitch`) and route `executePeriodSwitch` -> `handleTogglePaneImmediate(for: panel)` (finish/discard) or keep draft on cancel; when on the same cell with unchanged period, execute `handleTogglePaneImmediate(for: panel)` immediately preserving the draft.
   - Sync `engine.padSubChartCapacityConfig` from `lifecycle.coordinator.settings.settings.padSubChartCapacityConfig` on `onAppear` and `attachAppearanceObservers`, sync `isDraftSwitchAlertShieldActive` with `pendingDraftPeriodSwitch != nil`, explicitly call `engine.drawingSession.setDraftSwitchAlertShieldActive(false)` inside `.onDisappear`, and call `refreshShields()` in `ChartPanelsContainer` when `suppressStylePanelForLoupe` toggles.
   - Keep all anchored symbols required by `DrawingTapHitShieldTests` and `TrainingViewShellSourceGuardTests` intact!
7. Write `MultiGridPerfAndShieldUIKitTests.swift` covering 9-pane redraw isolation, 9-pane `CrosshairSyncBridge` sync, multi-grid loupe positioning, loupe suppression & shield re-arming, `.single(.cell4)` rendering + period bar + zoom shields, `syncPadGridLayout` temporary-zoom hold & resize/rotation exit, QuickSheet capacity persistence + `RenderStateBuilder` fallback capacity, draft-switch alert shield fail-closed blocking + `.togglePane` draft confirmation + `onDisappear` alert-shield reset (alert -> disappear -> reappear), and zoom/restore UI controls.

---

## Task 6: Verification, Catalyst Gate, Quality Check, Simulator Build & L2 Pre-PR Review

1. `swift test --package-path ios/Contracts --disable-sandbox` (0 failures, 0 warnings in `Sources/`).
2. `python3 .github/scripts/uikit-expected-tests.py > .github/scripts/catalyst-uikit-baseline.txt`
3. `bash .github/scripts/catalyst-gate.test.sh` (all pass).
4. Mac Catalyst `xcodebuild test` + `bash .github/scripts/catalyst-gate.sh` (`GATE PASS`, 0 warnings in `Sources/`).
5. `scripts/quality-check.sh --incremental --swift --base origin/main --enforce-mode lint` (`blocking=0`).
6. iOS / iPadOS Simulator `xcodebuild build` on both `KlineTrainerContracts-Package` and `KlineTrainer.xcodeproj` (`** BUILD SUCCEEDED **`, 0 warnings).
7. Independent L2 Pre-PR Review (`PASS`), record ledgers in `docs/superpowers/state/wp-a6-ipad-multigrid-interactions-state.md`, push branch & open PR with Chinese real-device acceptance checklist.
