# WP-A5 (`D2b-1`) Implementation Plan: iPad Multi-Grid `1×1~3×3` Layout Core, Active Red Border & Dynamic Per-Cell Sub-Chart Capacity

> **For agentic workers:** Follow this plan task-by-task in dependency order, keeping strictly inside WP-A5 (`D2b-1`) boundaries and zero-conflict boundaries with Track 2 (`WP-B4`).

- **Authoritative Spec**: `docs/superpowers/specs/2026-12-15-wp-a5-ipad-multigrid-core-design.md` (v5, L2 Spec Review `PASS`)
- **Branch**: `feat/wp-a5-ipad-multigrid-core` (branched from `origin/main @ 1bf67157`)
- **OS Target & Governance**: `IPHONEOS_DEPLOYMENT_TARGET = 17.6`, `ios/Contracts/Sources/` **0 compiler warnings**, Swift 6 Sendable discipline, Superpowers TDD (`test-driven-development`), `engineering-quality`.
- **Forbidden Paths (DO NOT MODIFY)**:
  - `backend/**`
  - `CONTRACT_VERSION` (`ios/Contracts/Sources/KlineTrainerContracts/Models/Models.swift:7`)
  - `docs/governance/m01-schema-versioning-contract.md`
  - `ios/Contracts/Tests/KlineTrainerContractsTests/ModelsTests.swift`
  - `ios/Contracts/Tests/KlineTrainerContractsTests/RenderStateBuilderTests.swift`
  - Non-goals deferred to `WP-A6` (`D2b-2`): no `2×4`/`3×4` templates, no click-cell-header-to-zoom-`1×1` interaction, no 9-pane dirty-rect frame-rate overhaul.

---

## Task Overview & Dependencies

1. **Task 1 — Core Models, Persistence & Adaptive Policies (Host-Pure)**: `MultiGridLayoutConfig.swift`, `Models.swift` (`PanelId` lines 58–60 only), `SessionPeriodState.swift`, `AppSettings.swift`, `SettingsDAOImpl.swift`, `AdaptiveLayoutPolicy.swift`, `SubChartCapacityPolicy.swift`, plus tests `MultiGridLayoutConfigTests.swift` & `MultiGridCapacityTests.swift`.
2. **Task 2 — Engine Generalization & Coordinators (Host-Pure)**: `TrainingEngine.swift`, `TrainingEngine+MultiGrid.swift`, `TrainingSessionCoordinator.swift`, `TrainingSessionCoordinator+Replay.swift`, `TrainingSessionCoordinator+Review.swift`, `TrainingSessionCoordinator+Epochs.swift`, exhaustive switch fix in `TrainingEnginePeriodPaneTests.swift`, plus `TrainingEngineMultiGridTests.swift`.
3. **Task 3 — Render, Crosshair Sync & Fail-Closed N-Cell Drawing Shields**: `RenderStateBuilder.swift`, `RenderSignposter.swift`, `DrawingSession.swift`, `DrawingShieldGeometry.swift`, `DrawingEditRouter.swift`, `DrawingLoupeGeometry.swift`, `DrawingLoupeView.swift`, `DrawingEdgeTapPolicy.swift`, `ChartContainerView.swift`, `ChartContainerView+CrosshairSync.swift`, `ChartContainerView+Legend.swift`, `KLineView+IndicatorLegend.swift`, contract-preserving guard update in `DrawingTapHitShieldTests.swift`.
4. **Task 4 — Multi-Grid Container, Layout Metrics, Controls & Settings UI**: `MultiGridChartContainer.swift`, `PadMultiGridSettingsSection.swift`, `TrainingLayoutMetrics.swift`, `PeriodSwipeTransitionLayout.swift`, `PeriodSwipeTransitionController.swift`, `DrawingStylePanelLayout.swift`, `SinglePanePeriodBar.swift`, `TradeActionBar.swift`, `ReviewControlBar.swift`, `TrainingKeyboardShortcutPolicy.swift`, `SettingsPeriodPaneView.swift`, `TrainingPeriodQuickSheet.swift`, `TrainingView.swift`, contract-preserving guard update in `TrainingViewShellSourceGuardTests.swift`.
5. **Task 5 — Live UIKit Multi-Grid Render, Sync, Active-Cell & Shield Tests**: `MultiGridRenderAndSyncUIKitTests.swift`.
6. **Task 6 — Full Verification, Catalyst Gate Sync, Quality Check & L2 Pre-PR Review**: `swift test`, Mac Catalyst `xcodebuild test` + baseline sync + `catalyst-gate.test.sh` & `catalyst-gate.sh`, iPhone/iPad Simulator builds, `./scripts/quality-check.sh --incremental --swift --base-ref origin/main`, L2 Pre-PR Review, cleanup & PR delivery.

---

## Task 1: Core Models, Persistence & Policies

### Files
- Create: `ios/Contracts/Sources/KlineTrainerContracts/Models/MultiGridLayoutConfig.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Models/Models.swift` (lines 58–60 ONLY — leave `CONTRACT_VERSION` at line 7 untouched)
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Models/SessionPeriodState.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/AppSettings.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerPersistence/Internal/SettingsDAOImpl.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/AdaptiveLayoutPolicy.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Geometry/SubChartCapacityPolicy.swift`
- Create: `ios/Contracts/Tests/KlineTrainerContractsTests/Models/MultiGridLayoutConfigTests.swift`
- Create: `ios/Contracts/Tests/KlineTrainerContractsTests/Geometry/MultiGridCapacityTests.swift`

### Concrete Design & Steps
1. **Extend `PanelId` in `Models.swift:58-60`**:
   - Cases: `.upper`, `.lower`, `.cell2`, `.cell3`, `.cell4`, `.cell5`, `.cell6`, `.cell7`, `.cell8` (`RawValue`: `"upper"`, `"lower"`, `"cell2"`...`"cell8"`).
   - Add `public static let allSlots: [PanelId]`, `public var slotIndex: Int` (`0...8`), `public init?(slotIndex: Int)`, and concise localized badge/title helpers (`shortDisplayName`, e.g., `S1`..`S9` / `upper`/`lower` preserved).
2. **Create `MultiGridLayoutConfig.swift`**:
   - `public enum MultiGridTemplate: String, Codable, Equatable, Hashable, Sendable, CaseIterable`:
     - Strictly 7 cases: `.grid1x1` (`"1x1"`), `.grid1x2` (`"1x2"`), `.grid2x1` (`"2x1"`), `.grid2x2` (`"2x2"`), `.grid2x3` (`"2x3"`), `.grid3x2` (`"3x2"`), `.grid3x3` (`"3x3"`). Never define `2x4` or `3x4`.
     - Properties: `rows: Int`, `columns: Int`, `cellCount: Int`, `panelIds: [PanelId]` (`Array(PanelId.allSlots.prefix(cellCount))`), `displayTitle: String` (`"1×1"`..`"3×3"`).
     - `fallback(forAvailablePeriodCount count: Int, orientation: MultiGridOrientation) -> MultiGridTemplate`: `count <= 1 -> .grid1x1`; `cellCount <= count -> self`; else pick largest `cellCount <= count` preferring matching aspect (if non-square) else `orientation` aspect (`.landscape`: `columns >= rows`; `.portrait`: `rows >= columns`).
     - `clampedForMaxColumns(_ maxColumns: Int, orientation: MultiGridOrientation) -> MultiGridTemplate`: if `columns <= maxColumns` return `self`; else largest `cellCount <= self.cellCount` with `columns <= maxColumns`, preferring `orientation` aspect on ties.
   - `public enum MultiGridOrientation: String, Equatable, Sendable, CaseIterable`: `.portrait`, `.landscape`.
   - `public struct MultiGridLayoutConfig: Codable, Equatable, Hashable, Sendable`:
     - `public var portraitTemplate: MultiGridTemplate?`
     - `public var landscapeTemplate: MultiGridTemplate?`
     - `public static let default = MultiGridLayoutConfig(portraitTemplate: nil, landscapeTemplate: nil)`
     - Tolerant decoder (`init(from:)` using optional `decodeIfPresent(String.self, ...)` + `MultiGridTemplate(rawValue:)` so unknown raw strings like `"2x4"` or `"3x4"` silently become `nil`) and `static func decodeTolerant(from json: String) -> MultiGridLayoutConfig`.
     - `func resolvedDesiredTemplate(for orientation: MultiGridOrientation, fallbackPaneMode: DefaultPaneMode) -> MultiGridTemplate`.
   - `public enum MultiGridAdaptivePolicy`:
     - `minimumMultiGridWidth: CGFloat = 560`
     - `minimumThreeColumnWidth: CGFloat = 720`
     - `minimumMultiGridHeight: CGFloat = 420`
     - `maxAllowedColumns(deviceFamily:containerSize:isCompactHorizontalSizeClass:) -> Int?` (`nil` on `.phone`, `isCompactHorizontalSizeClass`, non-finite bounds, `width < 560`, or `height < 420`; `2` when `560 <= width < 720`; `3` when `width >= 720 && height >= 420`).
   - `public struct PadGridLayoutSyncKey: Equatable, Sendable`:
     - Fields: `orientation: MultiGridOrientation`, `desiredTemplate: MultiGridTemplate`, `isCompactHorizontalSizeClass: Bool`, `maxAllowedColumns: Int?`, `availableOrder: [Period]` (intentionally excludes `periodStateRevision`).
   - `public struct ResolvedPadGridLayout: Equatable, Sendable`:
     - `desiredTemplate: MultiGridTemplate`
     - `effectiveTemplate: MultiGridTemplate`
     - `effectivePaneMode: PaneDisplayMode`
     - `usesMultiGrid: Bool`
     - `degradedForSplitView: Bool`
     - `assignedPeriods: [Period]`
     - `resolvedWindowStartIndex: Int`
     - `anchorPeriod: Period?`
   - `public enum MultiGridLayoutResolver`:
     - Deterministic `resolve(deviceFamily:containerSize:isCompactHorizontalSizeClass:config:availableOrder:fallbackPaneMode:anchorPeriod:preferredWindowStart:) -> ResolvedPadGridLayout`:
       1. Determine `orientation = (containerSize.width >= containerSize.height) ? .landscape : .portrait`.
       2. If `deviceFamily == .phone`: preserve non-multi-grid (`effectiveTemplate = (availableOrder.count <= 1 || fallbackPaneMode == .single) ? .grid1x1 : (orientation == .landscape ? .grid1x2 : .grid2x1)`, `effectivePaneMode = (effectiveTemplate == .grid1x1) ? .single(.upper) : .dual`, `usesMultiGrid = false`, `degradedForSplitView = false`).
       3. On `.padOrDesktop`:
          - Compute `desiredTemplate = config.resolvedDesiredTemplate(for: orientation, fallbackPaneMode: fallbackPaneMode)`.
          - **Rule A (Explicit `1×1` or `<= 1` period)**: If `desiredTemplate == .grid1x1` OR `availableOrder.count <= 1`:
            `effectiveTemplate = .grid1x1`, `effectivePaneMode = .single(.upper)`, `usesMultiGrid = false`, `degradedForSplitView = false`, `assignedPeriods = Array(availableOrder.prefix(1))`, `resolvedWindowStartIndex = 0`.
          - **Rule B (Narrow Split View / Slide Over: `maxAllowedColumns == nil`)**:
            Degrade to natural 2-pane: `effectiveTemplate = (orientation == .landscape) ? .grid1x2 : .grid2x1`, `effectivePaneMode = .dual`, `usesMultiGrid = false`, `degradedForSplitView = (desiredTemplate.cellCount >= 4)`.
          - **Rule C (Medium/Full iPad: `let maxCols = maxAllowedColumns!`)**:
            `clamped = desiredTemplate.clampedForMaxColumns(maxCols, orientation: orientation)`
            `effectiveTemplate = clamped.fallback(forAvailablePeriodCount: availableOrder.count, orientation: orientation)`
            `degradedForSplitView = false`
            - If `effectiveTemplate == .grid1x1`: `effectivePaneMode = .single(.upper)`, `usesMultiGrid = false`.
            - Else if `effectiveTemplate.cellCount >= 4`: `effectivePaneMode = .multiGrid(effectiveTemplate)`, `usesMultiGrid = true`.
            - Else (`effectiveTemplate.cellCount == 2`): `usesMultiGrid = false` (per Spec §2.3); if `effectiveTemplate` matches natural orientation (`portrait && .grid2x1` or `landscape && .grid1x2`), `effectivePaneMode = .dual` (enabling 2-pane single/dual toggle); if user explicitly selected cross-orientation (`portrait && .grid1x2` or `landscape && .grid2x1`), `effectivePaneMode = .multiGrid(effectiveTemplate)` (so `MultiGridChartContainer` renders exact rows × cols without losing orientation).
       4. Window slicing: clamp `start = preferredWindowStart` into `0...max(0, availableOrder.count - effectiveTemplate.cellCount)`; if `anchorPeriod` is in `availableOrder` at index `anchorIdx` and outside `start..<(start + cellCount)`, shift `start` minimally to keep `anchorIdx` inside the slice; `assignedPeriods = Array(availableOrder[start..<min(availableOrder.count, start + effectiveTemplate.cellCount)])`.
   - `public enum PadGridSyncDecision`:
     - Pure host-testable helper `shouldApplyResolvedLayout(resolved: ResolvedPadGridLayout, currentPaneMode: PaneDisplayMode, lastSyncKey: PadGridLayoutSyncKey?, currentSyncKey: PadGridLayoutSyncKey, isExplicitTrigger: Bool) -> Bool`:
       - Returns `true` when `isExplicitTrigger` (`onAppear`, QuickSheet grid edit / "恢复全局"), OR `lastSyncKey != currentSyncKey`, OR (`resolved.usesMultiGrid && currentPaneMode != resolved.effectivePaneMode`).
       - Returns `false` when `lastSyncKey == currentSyncKey`, `!resolved.usesMultiGrid`, and `!isExplicitTrigger` (preserving manual `.dual ↔ .single` toggles uniformly in BOTH normal 2-pane and degraded Split View 2-pane!).
3. **Update `SessionPeriodState.swift`**:
   - Add `PaneDisplayMode.multiGrid(MultiGridTemplate)` (`kind = "multiGrid"`, `template = rawValue`; unknown `kind` continues to throw `DecodingError.dataCorruptedError`).
   - Add `isMultiPanel`, `visiblePanels`, `visiblePanelCount`, `multiGridTemplate` on `PaneDisplayMode`.
   - Add `public var multiGridConfig: MultiGridLayoutConfig? = nil` and `public var multiGridWindowStartIndex: Int? = nil` to `SessionPeriodPaneState` with backward-compatible `decodeIfPresent`, propagating them unconditionally in every `init`, `SessionPeriodPlanner` branch (`resolveInitialSessionState`, `resolveFreshSession`, `reconcileDualPane`, `reconcileSinglePane`, `reconcileMultiGrid`, `applySessionPeriodOrder`), and clamping `multiGridWindowStartIndex` + deriving periods for visible slots `0..<cellCount`.
4. **Update `AppSettings.swift` & `SettingsDAOImpl.swift`**:
   - Add `public var multiGridLayoutConfig: MultiGridLayoutConfig = .default` to `AppSettings` (default parameter in `init` so existing callers remain untouched).
   - Add `keyMultiGridLayoutConfig = "multi_grid_layout_config"` in `SettingsDAOImpl`, load via `MultiGridLayoutConfig.decodeTolerant`, persist via `saveDefaultableJSONSetting`, and include in `repairAllToDefaults`'s `deleteSettingsKeys`.
5. **Update `SubChartCapacityPolicy.swift`**:
   - Preserve exact `.compactPhone` and `.largeTabletOrDesktop` (`.single`/`.dual`: `300/230/160/110`) branches untouched.
   - Add `case .multiGrid(let template)` on `.largeTabletOrDesktop`:
     - `panelHeight == nil || !panelHeight.isFinite` → `template.rows >= 3 ? 1 : 2`
     - `>= 420` → `4`, `>= 370` → `3`, `>= 295` → `2`, `>= 210` → `1`, `< 210` → `0`.
   - Add defensive `.multiGrid` case on `.compactPhone`.
6. **Tests (TDD)**: Write `MultiGridLayoutConfigTests.swift` and `MultiGridCapacityTests.swift` covering all Spec §3 requirements and run `swift test --package-path ios/Contracts --filter "MultiGrid|SubChartCapacityPolicyTests|SettingsDAOTests"`.

---

## Task 2: Generalize `TrainingEngine` & Coordinators (1–9 Panels)

### Files
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingEngine.swift`
- Create: `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingEngine+MultiGrid.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator+Replay.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator+Review.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator+Epochs.swift`
- Modify (minimal exhaustive switch ONLY): `ios/Contracts/Tests/KlineTrainerContractsTests/TrainingEnginePeriodPaneTests.swift`
- Create: `ios/Contracts/Tests/KlineTrainerContractsTests/TrainingEngineMultiGridTests.swift`

### Concrete Design & Steps
1. **Panel State & Lazy Animators (`TrainingEngine.swift` + `TrainingEngine+MultiGrid.swift`)**:
   - Keep stored `@Observable public let upperPanel: PanelViewState` and `lowerPanel: PanelViewState`. Add stored `extraPanelStates: [PanelId: PanelViewState]` (`.cell2`..`.cell8`) and `public var sessionMultiGridConfig: MultiGridLayoutConfig`, `public private(set) var multiGridWindowStartIndex: Int`.
   - Keep `init` invoking `decelerationDriverFactory` **strictly twice** (only `.upper`, `.lower`). Retain `self.decelerationDriverFactory = decelerationDriverFactory` and `extraAnimators: [PanelId: DecelerationAnimator]` created lazily in `animator(for:)` with `onUpdate` / `onBoundaryCrossed` wired identically to `.upper`/`.lower`.
   - Store `[PanelId: ActiveDecel]`, `[PanelId: CGFloat]`, `[PanelId: HorizontalBoundaryEdge]`, `[PanelId: CGRect]` in dictionary storage alongside `.upper`/`.lower` helpers so `activeBoundsFor`, `dragRawFor`, `overscrollEdgeFor`, `renderBounds`, `recordRenderBounds`, `panelState(_:)`, `period(of:)`, `reduce(_:on:)` handle all 9 `PanelId` cases uniformly.
   - Public read accessor: `public func panelState(for panel: PanelId) -> PanelViewState` and `public func period(of panel: PanelId) -> Period`.
2. **Visible-Only Fan-Out vs All-Instantiated Teardown**:
   - `requiredDrawingPanels` returns `paneMode.visiblePanels`.
   - `followers(of leader: PanelId) -> [PanelId]` returns `paneMode.visiblePanels.filter { $0 != leader }` and `propagateLinkage(fromLeader:)` iterates `for f in followers(of: leader)`.
   - `advanceAndAccount(panel:)`, `jumpToEnd()` iterate all visible (and reset any instantiated) panel states cleanly.
   - `allInstantiatedSlots: [PanelId]` = `[.upper, .lower] + Array(extraAnimators.keys)` (or `PanelId.allSlots` where state/animator exists). `stopAllDeceleration()`, `settleDeceleration(initiatedBy:)`, and `onSceneActivated()` stop and settle **every instantiated animator** and clear transient drag/bounds/overscroll on removed slots BEFORE propagating linkage from an initiating visible leader.
   - `cleanupHiddenSlots(previousVisible: [PanelId], nextVisible: [PanelId])`: stops animators and purges `activeBounds`, `dragRaw`, `pinchBase`, `activeHorizontalOverscrollEdge`, `lastRenderedBounds` for every slot in `previousVisible` that is absent from `nextVisible`, BEFORE updating `paneMode`.
3. **Unconditional `activePanel` Invariant & Separated Action Contracts**:
   - Enforce `if !paneMode.visiblePanels.contains(activePanel) { activePanel = paneMode.visiblePanels.first ?? .upper }` at `init` and after every `paneMode` mutation.
   - `setActivePanel(_ panel: PanelId)`: `guard paneMode.isMultiPanel, paneMode.visiblePanels.contains(panel), activePanel != panel else { return }`, sets `activePanel = panel`, bumps `periodStateRevision &+= 1` (and intentionally does NOT change `PadGridLayoutSyncKey`).
   - `buy(panel:shares:)`, `sell(panel:shares:)`, `holdOrObserve(panel:)`: clamp non-visible `panel` to `activePanel`, delegate to `advanceAndAccount(panel: effectivePanel)`.
   - `stepReviewForward()`: under `guard flow.canAdvance()`, picks finest (`minimum stepsForPeriod > 0`) among `paneMode.visiblePanels` and calls `advanceAndAccount(panel: target)` directly (no mutation of `activePanel`).
   - `stepReviewForward(panel requested: PanelId)`: under `guard flow.canAdvance()`, in 1-cell modes (`.single(p)` or `.grid1x1`) advances `visiblePanel` iff `stepsForPeriod > 0`; in multi-panel (`visiblePanels.count >= 2`) resolves `target = visiblePanels.contains(requested) ? requested : activePanel`, advances `target` via `advanceAndAccount(panel: target)` if `stepsForPeriod > 0`, else falls back in `visiblePanels` order to first visible panel with `stepsForPeriod > 0` (never advancing hidden panels, never mutating `activePanel`; no-op if all visible exhausted).
4. **Atomic Layout Commit (`applyPadGridLayout`), Window Shift & Toggle Preservation**:
   - `TrainingEngine.applyPadGridLayout(_ resolved: ResolvedPadGridLayout)`:
     - Preserves `sessionMultiGridConfig` (desired config) untouched!
     - Checks if effective `paneMode`, visible panel periods, `multiGridWindowStartIndex`, or clamped `activePanel` actually changed; if nothing changed, returns without bumping `periodStateRevision`.
     - Otherwise executes atomically in exact order:
       1. Commit or cancel any active drawing text edit (`DrawingEditRouter.commitOrCancelTextEdit(engine: self)`).
       2. Stop all instantiated animators (`stopAllDeceleration()`) and call `cleanupHiddenSlots(previousVisible: previousVisible, nextVisible: nextVisible)` before changing `paneMode`.
       3. Update `paneMode`, visible panel `.period` (`reduce(.periodComboSwitched)`, reset offset, reconcile visibleCount), `multiGridWindowStartIndex`, anchor `activePanel` to previous active period if still visible (else `visiblePanels[0]`), and bump `periodStateRevision &+= 1`.
       4. Call `drawingSession.reconcileVisiblePanels(paneMode.visiblePanels)` BEFORE `restoreDrawingSessionAfterPeriodChange()` (pruning removed-slot mappers, shields, text-input shields, pending anchors, text edit, and selection before re-arming visible panels).
   - Also call `drawingSession.reconcileVisiblePanels(paneMode.visiblePanels)` (after hidden-slot text edit commit/cancel & animator cleanup, before re-arming) inside `applyReconciledPeriodPaneState(_:)`, `enterSinglePane(_:)`, and `returnToDualPane(from:available:)`.
   - `switchPeriodCombo(direction:)`: in `.multiGrid(let template)`, shifts `multiGridWindowStartIndex` by `±1` clamped to `0...max(0, available.count - template.cellCount)`, updates all visible panels cleanly, preserves active period or clamps `activePanel`, and calls `drawingSession.reconcileVisiblePanels(paneMode.visiblePanels)` then `restoreDrawingSessionAfterPeriodChange()`.
   - Engine shrink regression test: arm/shield `.cell8` in `3×3`, shrink to `2×2` via `applyPadGridLayout`, and assert `.cell8` mapper, shield, text-input shield, pending anchor, and selection are removed cleanly without calling `reconcileVisiblePanels` manually in the test.
   - `togglePaneMode(for:)`: returns `.switched(paneMode)` as no-op when `case .multiGrid = paneMode`.
   - `sessionPeriodPaneState` computed property & `init`/`make`: accept/propagate `initialMultiGridConfig`, `initialMultiGridWindowStartIndex`, and slot periods cleanly through `TrainingSessionCoordinator*.swift`.
5. **Tests (TDD)**: Write `TrainingEngineMultiGridTests.swift` and run `swift test --package-path ios/Contracts --filter "TrainingEngineMultiGridTests|TrainingEnginePeriodPaneTests|TrainingEngineJumpToEndTests"`.

---

## Task 3: Render, Crosshair Sync & Fail-Closed N-Cell Drawing Shields

### Files
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/RenderStateBuilder.swift` (NOT `RenderStateBuilderTests.swift`!)
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/RenderSignposter.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingSession.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingShieldGeometry.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingEditRouter.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingLoupeGeometry.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/DrawingLoupeView.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingEdgeTapPolicy.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/ChartContainerView.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/ChartContainerView+CrosshairSync.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/ChartContainerView+Legend.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/KLineView+IndicatorLegend.swift`
- Modify (contract-preserving guard update ONLY at lines 154–156, 186–188): `ios/Contracts/Tests/KlineTrainerContractsTests/Render/DrawingTapHitShieldTests.swift`

### Concrete Design & Steps
1. **`DrawingSession.swift` Symmetric Tri-State Shields & Shared Accessor**:
   - Store `@ObservationIgnored public private(set) var isStylePanelShieldActive: Bool = false`, `textInputShieldStates: [Int: PanelShield] = [:]`, `@ObservationIgnored public private(set) var isTextInputShieldActive: Bool = false`, alongside existing `shield: [Int: PanelShield]` and compatibility projection `textInputShields: [Int: CGRect]`.
   - Index `viewportMappers`, `shield`, `textInputShieldStates`, and `textInputShields` by `panel.slotIndex` (`0...8`).
   - Methods:
     - `setStylePanelPending(panels: [PanelId])`: `isStylePanelShieldActive = true`; for `p in panels`, `shield[p.slotIndex] = .pending` (also prune non-visible).
     - `applyResolvedStyleShields(_ shields: [PanelId: PanelShield])`: `isStylePanelShieldActive = true`; `shield.removeAll()`; write every entry at `p.slotIndex`.
     - `clearAllShields()`: `isStylePanelShieldActive = false`; `shield.removeAll()` (also clear all 0–8 slots).
     - `setTextInputShieldPending(panels: [PanelId])`: `isTextInputShieldActive = true`; `textInputShieldStates.removeAll()`; `textInputShields.removeAll()`; for `p in panels`, `textInputShieldStates[p.slotIndex] = .pending`.
     - `applyResolvedTextInputShields(_ shields: [PanelId: PanelShield])`: `isTextInputShieldActive = true`; `textInputShieldStates.removeAll()`; `textInputShields.removeAll()`; for `(p, s)` in shields: store `textInputShieldStates[p.slotIndex] = s`, and if `case .rect(let r) = s`, set `textInputShields[p.slotIndex] = r`.
     - Keep legacy `setTextInputShield(_ rect: CGRect?, panel: PanelId)` updating both `textInputShieldStates[key] = rect.map { .rect($0) } ?? .unshielded` and `textInputShields[key]` so existing tests continue working.
     - `clearTextInputShields()`: `isTextInputShieldActive = false`; `textInputShieldStates.removeAll()`; `textInputShields.removeAll()`.
     - **Single Shared Accessor**: `public func isPointShielded(_ point: CGPoint, on panel: PanelId) -> Bool`:
       - Checks `shield[panel.slotIndex]`: `.pending -> true`, `.rect(r) -> if r.contains(point) { return true }`, `.unshielded -> break`, `nil -> if isStylePanelShieldActive { return true }`.
       - Checks `textInputShieldStates[panel.slotIndex]`: `.pending -> true`, `.rect(r) -> if r.contains(point) { return true }`, `.unshielded -> break`, `nil -> if isTextInputShieldActive { return true } else if textInputShields[panel.slotIndex]?.contains(point) == true { return true }`.
       - Returns `false`.
     - `reconcileVisiblePanels(_ visiblePanels: [PanelId])`: clears `viewportMappers`, `shield`, `textInputShieldStates`, `textInputShields`, `pendingAnchors` (when `pendingAnchorPanel` isn't visible), `activeTextEdit` (when `activeTextEdit?.panel` isn't visible), `selectedPanel` / selection for any hidden panel.
     - Fallback panel resolution (`DrawingSession.swift:377`): generalize beyond binary `.upper`/`.lower`.
2. **`DrawingShieldGeometry.swift`**:
   - Add `enum MultiGridPanelShieldResolution: Equatable, Sendable { case clearAll, pendingAll, resolved([PanelId: DrawingSession.PanelShield]) }`.
   - Implement `resolveMultiGridStyleShields(visiblePanels:stylePanelVisible:overlayFrame:panelFrames:)` and `resolveMultiGridTextInputShields(visiblePanels:showsTextInputBar:overlayFrame:panelFrames:)`: fail-closed `.pendingAll` whenever `overlayFrame == nil` OR any panel in `visiblePanels` has no valid finite frame in `panelFrames`.
   - Retain existing 2-pane `resolveStyleShields` & `resolveTextInputShields` intact for `DrawingShieldGeometryTests.swift` and legacy guards.
3. **Migrate All Shield & Slot Consumers**:
   - `DrawingEditRouter.swift:134-145`: `passesPanelShields` delegates to `!session.isPointShielded(point, on: panel)`.
   - `DrawingEditRouter.swift:578,634`: use `edit.panel.slotIndex` and `panel.slotIndex`.
   - `RenderStateBuilder.swift` (lines 116, 212, 297, 306, 397, 401, 492): replace `panel == .upper` with `engine.panelState(for: panel)` and `panel.slotIndex` (keep `RenderStateBuilderTests.swift` 100% untouched).
   - `RenderSignposter.swift`: handle `.cell2`..`.cell8` cleanly in interval naming.
   - `ChartContainerView.swift`, `ChartContainerView+CrosshairSync.swift`, `ChartContainerView+Legend.swift`, `KLineView+IndicatorLegend.swift`: replace binary `.upper ? upperPanel : lowerPanel` with `engine.panelState(for: panel)`; migrate `isPointShielded(_:in:)` and `handleDrawingTap` to `session.isPointShielded(point, on: panel)`; activate synced crosshair across `engine.paneMode.visiblePanels` whenever `engine.paneMode.isMultiPanel`.
   - `DrawingLoupeGeometry.swift`, `DrawingLoupeView.swift`, `DrawingEdgeTapPolicy.swift`: guard multi-grid gracefully (`loupeFrame` returns `.zero` or falls back cleanly when >2 panels without binary misclassification; `DrawingEdgeTapPolicy` only forwards when `.dual && .vertical`).
4. **Update `DrawingTapHitShieldTests.swift:154-156,186-188`**: update literal string checks on `ChartContainerView.swift` to `cc.contains("session.isPointShielded(")` AND assert fail-closed `shield[` / `textInputShieldStates[` tri-state checks inside `DrawingSession.swift`, retaining all existing behavioral & `resolveStyleShields` / `DrawingUpperPanelFrameKey` checks.

---

## Task 4: Multi-Grid Container, Layout Metrics, Controls & Settings UI

### Files
- Create: `ios/Contracts/Sources/KlineTrainerContracts/UI/MultiGridChartContainer.swift`
- Create: `ios/Contracts/Sources/KlineTrainerContracts/UI/PadMultiGridSettingsSection.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingLayoutMetrics.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/ChartEngine/PeriodSwipeTransitionLayout.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/PeriodSwipeTransitionController.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/DrawingStylePanelLayout.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/SinglePanePeriodBar.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/TradeActionBar.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/ReviewControlBar.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingKeyboardShortcutPolicy.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsPeriodPaneView.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingPeriodQuickSheet.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingView.swift`
- Modify (contract-preserving guard update ONLY): `ios/Contracts/Tests/KlineTrainerContractsTests/Render/TrainingViewShellSourceGuardTests.swift`

### Concrete Design & Steps
1. **`MultiGridChartContainer.swift`**:
   - Renders `template.rows` × `template.columns` equal-proportioned grid cells (`template.panelIds`) with `1pt` dividers and optional cell period badge / tap-to-activate (`engine.setActivePanel(panelId)`).
   - Displays exclusive `2pt` active red border (`TrainingPanelHighlight.shouldShowRedBorder`) on the active cell when `paneMode.isMultiPanel` (`cellCount >= 2`).
   - Passes dynamic `panelHeight` to `ChartContainerView` so `SubChartCapacityPolicy` computes live per-cell sub-chart capacity (0–4).
   - Reports `[PanelId: CGRect]` frames in `"chart"` coordinate space via a `PreferenceKey` (`MultiGridPanelFramesKey`) so `TrainingView` tracks every visible cell's geometry and prunes removed cells.
2. **Switch Exhaustiveness Across UI/Layout Helpers**:
   - `SinglePanePeriodBar.swift`: `TrainingPanelHighlight.shouldShowRedBorder(...)` uses `paneMode.isMultiPanel`.
   - `TradeActionBar.swift` & `ReviewControlBar.swift`: when `paneMode.visiblePanelCount > 2`, present a compact `Menu` pill listing all visible panels (`slotIndex + 1`, `period.shortLabel`) to select active panel; keep `.dual` segmented toggle and `.single` badge untouched.
   - `TrainingKeyboardShortcutPolicy.swift`: handle keys `"1"`..`"9"` via 1-based indexing `n in 1...9`, returning `.selectActivePanel(visiblePanels[n - 1])` when `paneMode.isMultiPanel && n <= paneMode.visiblePanelCount`.
   - `TrainingLayoutMetrics.swift`, `PeriodSwipeTransitionLayout.swift`, `PeriodSwipeTransitionController.swift`, `DrawingStylePanelLayout.swift`: add clean `.multiGrid` handling (`.multiGrid` switches period window or auto-dodges relative to active panel without crashing or altering existing `.single`/`.dual` paths).
3. **Settings & Quick Sheet (`PadMultiGridSettingsSection.swift`, `SettingsPeriodPaneView.swift`, `TrainingPeriodQuickSheet.swift`)**:
   - `PadMultiGridSettingsSection` rendered ONLY when `deviceFamily == .padOrDesktop` (iPhone UI 100% untouched):
     - Independent **竖屏网格** and **横屏网格** template pickers offering legacy `跟随默认双/单屏` (`nil`) + the 7 legal `MultiGridTemplate` options (`1×1`..`3×3`).
     - Live effective fallback template & period-allocation preview derived from the enabled period order (highlighting automatic fallback if enabled period count `< template.cellCount`, e.g. v2 6 periods with `3×3`).
   - `TrainingPeriodQuickSheet`: session-scoped iPad portrait/landscape grid selection + "恢复全局" resets both period order and `multiGridLayoutConfig`.
4. **Wire `TrainingView.swift`**:
   - Keep `DrawingStylePanel.swift` completely untouched (no `.padding(`!).
   - Wire `PadGridLayoutSyncKey` + `PadGridSyncDecision.shouldApplyResolvedLayout(...)` in `onAppear`, `.onChange(of: syncKey)`, and QuickSheet callbacks (suppressing automatic re-apply when `syncKey` is unchanged so manual `.dual ↔ .single` toggles inside BOTH normal 2-pane AND Split-View-degraded 2-pane layouts are never overwritten on `periodStateRevision` bumps!).
   - Mount `MultiGridChartContainer` inside `ChartPanelsContainer` when `case .multiGrid(let template) = engine.paneMode` (while keeping `upperPanel:`/`lowerPanel:` parameters and optional `multiGridPanel: (() -> MultiGridContent)? = nil` defaulting to `nil` so `DrawingLayoutInvariantTests` compiles unchanged!).
   - Wire `refreshTextInputShields()` and `refreshShields()` for both `.single`/`.dual` (`.hold -> setTextInputShieldPending`) and `.multiGrid` (`resolveMultiGrid*`).
   - Clear primary & synced crosshairs when `engine.paneMode` or `engine.periodStateRevision` changes.
   - Update `TrainingViewShellSourceGuardTests.swift` contract-preservingly (retaining all existing single/dual assertions while verifying `paneMode.isMultiPanel` & multi-grid assertions).

---

## Task 5: Live UIKit Multi-Grid Suite & Cross-Task Test Matrix Verification

> Tasks 1 and 2 create and pass the host-pure files `MultiGridLayoutConfigTests.swift`, `MultiGridCapacityTests.swift`, and `TrainingEngineMultiGridTests.swift`. Task 5 completes the remaining assertions in those three suites and creates the UIKit suite `MultiGridRenderAndSyncUIKitTests.swift`:

1. `ios/Contracts/Tests/KlineTrainerContractsTests/Models/MultiGridLayoutConfigTests.swift` (created in Task 1):
   - 7 legal templates (`rows`, `columns`, `cellCount`, `panelIds`); rejection of `"2x4"` and `"3x4"` by `MultiGridTemplate(rawValue:)` and `decodeTolerant`.
   - Legacy `AppSettings` (`nil` defaults), `SettingsDAOImpl` roundtrip + `repairAllToDefaults`.
   - Period-count fallback matrix (`N = 9, 6 (v2), 5, 4, 3, 2, 1`).
   - Split View narrow (`320/375/438pt` & compact), medium (`678pt` max 2 cols), explicit `1×1` stays single at narrow widths, explicit portrait `1×2` / landscape `2×1` mapping, `PadGridSyncDecision` degraded-Split-View `dual → single → dual` + widening restoration, and iPhone ignores multi-grid.
2. `ios/Contracts/Tests/KlineTrainerContractsTests/Geometry/MultiGridCapacityTests.swift` (created in Task 1):
   - Uses explicit chrome subtraction (`usableHeight = screenHeight - 160pt`) + `ChartPanelFrames.split(in: CGRect(x: 0, y: 0, width: cellW, height: cellH), subChartCount: cap).mainChart.height` across iPad mini 7 (`744×1133` / `1133×744`), 2017 iPad Pro 10.5" (`834×1112` / `1112×834`), and 2017 iPad Pro 12.9" (`1024×1366` / `1366×1024`) for all 7 templates:
     - `cellH < 210` → `cap == 0` (`mainChart.height == cellH >= 150pt`),
     - `210 <= cellH < 295` → `cap == 1` (`mainChart.height == 0.75 * cellH >= 157pt`),
     - `295 <= cellH < 370` → `cap == 2` (`mainChart.height == 0.60 * cellH >= 177pt`),
     - `370 <= cellH < 420` → `cap == 3` (`mainChart.height == 0.46 * cellH >= 170pt`),
     - `cellH >= 420` → `cap == 4` (`mainChart.height == 0.40 * cellH >= 168pt`);
     overall oracle: across every valid 1×1..3×3 configuration on all 3 iPad devices/orientations, `mainChart.height >= 150.0` AND `mainChart.height >= cellH * 0.40`.
   - `nil` / `NaN` / `infinity` heights (`>= 3` rows -> `1`, else `2`).
   - Verify `.single` / `.dual` (`300/230/160/110`) and `.compactPhone` untouched.
3. `ios/Contracts/Tests/KlineTrainerContractsTests/TrainingEngineMultiGridTests.swift` (created in Task 2):
   - Init `decelerationDriverFactory` call count `== 2`; lazy creation for `.cell2`..`.cell8`.
   - Hidden-slot animator stop + transient state (`activeBounds`, `dragRaw`, `pinchBase`, `overscroll`, `lastRenderedBounds`) cleanup AND automatic `drawingSession.reconcileVisiblePanels` shrink cleanup (`3×3` `.cell8` armed/shielded -> `applyPadGridLayout` shrink to `2×2` removes `.cell8` mapper/shield/selection/textEdit).
   - Unconditional `activePanel ∈ visiblePanels` invariant across all modes incl. `.grid1x1`.
   - `buy`, `sell`, `holdOrObserve` strictly execute on red-border active cell's period without mutating `activePanel`.
   - `stepReviewForward()` (finest visible) & `stepReviewForward(panel:)` (visible-only fallback without mutating `activePanel`), verifying exact tick deltas in requested, finest, and active-exhausted-fallback cases (zero advancement of hidden slots).
   - Vertical window shift (`switchPeriodCombo`) across `3×3`/`2×2`/`2×3`.
   - Legacy & multi-grid `PendingTraining` / `PendingReplay` encode/decode/resume roundtrips.
   - Split View degrade & widen restore preserving `sessionMultiGridConfig`, plus degraded Split View `dual → single → dual` manual toggle preservation regression.
   - Keyboard shortcuts `"1"`..`"9"` (1-based indexing `visiblePanels[n - 1]`), Settings & QuickSheet resolver tests.
4. `ios/Contracts/Tests/KlineTrainerContractsTests/Render/MultiGridRenderAndSyncUIKitTests.swift` (**new file created in Task 5**, `#if canImport(UIKit)`):
   - 4-cell (`2×2`) & 9-cell (`3×3`) `ChartContainerView` + `KLineView` render with dynamic per-cell sub-chart capacity.
   - Visible-cell tap activation, bottom-bar `Menu` slot selection, and exclusive single red-border presentation across `.upper`..`.cell8`.
   - Hosted `UIHostingController` (`TrainingView`) Split-View integration test: narrow degraded `.dual` -> manual toggle to `.single` -> unchanged `syncKey` preserves `.single` across `periodStateRevision` updates -> widened container size changes `syncKey` and restores desired `.multiGrid`.
   - `CrosshairSyncBridge` broadcast across all 4/9 visible cells + clean teardown on mode/revision change.
   - `.cell2` / `.cell8` style + text-input shield touch enforcement (`DrawingEditRouter` & `ChartContainerView`):
     (a) resolved non-intersecting `.unshielded` admits valid taps while overlay visible,
     (b) intersecting `.rect` blocks inside and admits outside,
     (c) missing geometry after prior `.rect` -> `.pendingAll` (multi-grid) / `.hold -> setTextInputShieldPending` (legacy `.dual`/`.single`), overwriting `.rect` and blocking touches everywhere fail-closed,
     (d) `clearTextInputShields()` / `clearAllShields()` / `reconcileVisiblePanels` cleanly resets/removes hidden slots with zero ghost shields or lines.

---

## Task 6: Verification, Catalyst Baseline Sync, Quality Check & L2 Pre-PR Review

1. Run `swift test --package-path ios/Contracts` (verify 0 `Sources/` warnings and 100% pass).
2. Run Mac Catalyst full test suite (`xcodebuild test -scheme KlineTrainerContracts-Package -destination 'platform=macOS,variant=Mac Catalyst' -only-testing:KlineTrainerContractsTests -derivedDataPath /tmp/derived -resultBundlePath /tmp/catalyst.xcresult | tee /tmp/catalyst-build.log`).
3. Sync `.github/scripts/catalyst-total-baseline.txt` and `.github/scripts/catalyst-uikit-baseline.txt` per repository Catalyst gate rules, then verify `bash .github/scripts/catalyst-gate.test.sh` and `bash .github/scripts/catalyst-gate.sh /tmp/catalyst-build.log` (`GATE PASS`, 0 `Sources/` warnings).
4. Build iPhone Simulator (`generic/platform=iOS Simulator`) and concrete iPad Simulator via `xcodebuild build`.
5. Run `./scripts/quality-check.sh --incremental --swift --base-ref origin/main` and fix any issues.
6. Commit changes on `feat/wp-a5-ipad-multigrid-core` (do NOT stage `.agc/` or unrelated untracked mockup), run **L2 Independent Pre-PR Review** across the full branch diff (`origin/main..HEAD`, fresh L2 candidate selection), address any blockers and re-verify, record the Pre-PR ledger tied to the reviewed commit SHA in `docs/superpowers/state/wp-a5-ipad-multigrid-core-state.md`, remove temporary `/tmp/wp_a5_*` review captures, push branch, and create the PR with the L2 Pre-PR ledger and a non-programmer Chinese real-device acceptance checklist.
