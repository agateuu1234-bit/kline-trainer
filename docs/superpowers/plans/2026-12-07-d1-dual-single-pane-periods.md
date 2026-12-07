# D1 Implementation Plan: WenHua-Style Dual/Single Pane Switching & Custom 9-Period Order with Dual-Track Persistence

- **Date:** 2026-12-07
- **Spec:** `docs/superpowers/specs/2026-12-07-d1-dual-single-pane-periods-design.md` (L2 Spec Review Round 2: `PASS`)
- **Baseline:** `origin/main` @ `d924a791` (PR #269 + PR #272 merged)
- **Branch:** `feat/d1-dual-single-pane-periods`
- **Hard Governance Invariants:**
  - `CONTRACT_VERSION == "1.19"` (`ios/Contracts/Sources/KlineTrainerContracts/Models/Models.swift`)
  - `app.sqlite` `PRAGMA user_version == 10` (`0012_v1.19_trainingset_clock`) — **Zero SQLite DDL Migration**
  - `M01MatrixSyncGuardTests`, `UserVersionAssertionGuardTests`, `TrainingViewShellSourceGuardTests`, `DefaultSettingsDAOTests`, and `backend/tests/test_frozen_contract_texts.py` remain 100% green without altering frozen governance docs.

---

## Verification Commands Reference (From `.github/workflows/`)

1. **Host unit + persistence suite (every Slice 1 & 2 task):**
   ```bash
   swift test --package-path ios/Contracts
   ```
2. **Mac Catalyst full UIKit/SwiftUI compile + tests + zero-warning gate (after Slice 3):**
   ```bash
   (cd ios/Contracts && rm -rf /tmp/catalyst.xcresult && set -o pipefail && \
     xcodebuild test \
       -scheme KlineTrainerContracts-Package \
       -destination 'platform=macOS,variant=Mac Catalyst' \
       -only-testing:KlineTrainerContractsTests \
       -derivedDataPath /tmp/derived \
       -resultBundlePath /tmp/catalyst.xcresult 2>&1 | tee /tmp/catalyst-build.log)
   bash .github/scripts/catalyst-gate.sh /tmp/catalyst-build.log
   ```
3. **iOS Simulator app target build-for-running (after Slice 3):**
   ```bash
   set -o pipefail && xcodebuild build \
     -project ios/KlineTrainer/KlineTrainer.xcodeproj \
     -scheme KlineTrainer \
     -destination 'generic/platform=iOS Simulator' \
     -derivedDataPath /tmp/app-derived \
     CODE_SIGNING_ALLOWED=NO 2>&1 | tee /tmp/app-build.log
   grep -F "** BUILD SUCCEEDED **" /tmp/app-build.log
   ```
4. **Frozen backend contract guard (before PR):**
   ```bash
   pytest backend/tests/test_frozen_contract_texts.py
   ```

---

## Slice 1 — Pure Models, Planners, Loupe/Shield Geometry & Legend Safe-Band Layout (Host-Testable, Zero UIKit)

### Task 1.1: Make `PanelId` String-backed `Codable`
- **Modify:** `ios/Contracts/Sources/KlineTrainerContracts/Models/Models.swift`
- **Change:** Update `public enum PanelId: Equatable, Sendable` to `public enum PanelId: String, Codable, Equatable, Sendable { case upper, lower }`.
  - Note (per Spec §7 advisory): Intentionally do NOT add redundant explicit `Hashable` so compiler never warns on redundant conformance (payloadless enum already synthesizes `Hashable`). If downstream compiler complains under Swift 6 / Catalyst, add `Hashable` only if required.
- **Verify:** `swift test --package-path ios/Contracts` compiles & passes immediately.

### Task 1.2: Global Config Domain Model (`PeriodPaneConfig`) + TDD
- **Test First (`ios/Contracts/Tests/KlineTrainerContractsTests/PeriodPaneConfigTests.swift`):**
  - Default value: `enabledOrder == [.m3, .m15, .m60, .daily, .weekly, .monthly]`, `defaultPaneMode == .dual`, `defaultDualPair == PeriodPair(upper: .m60, lower: .daily)`, `defaultSinglePeriod == .daily`.
  - All 9 periods order: `allPeriodsSmallToLarge` has `[.m1, .m3, .m5, .m15, .m30, .m60, .daily, .weekly, .monthly]`; `allPeriodsLargeToSmall` is exact reverse.
  - Minimum 2 enabled guard: `toggling` down from 2 enabled periods refuses removal with `"至少保留 2 个周期"`; down from 3 succeeds cleanly; enabling a disabled period appends it to `enabledOrder`.
  - `moving(fromOffsets:toOffset:)` preserves valid adjacent pairs or smoothly reconciles.
  - `adjacentPairs`: exact zip of consecutive items in `enabledOrder` (supports large-to-small ordering without `upper < lower` enforcement).
  - Quick presets: `sortedSmallToLarge()`, `sortedLargeToSmall()`, `resetAllNine()`, `resetCommonPreset()`.
  - `reconcile(afterEditing:candidate:)`: returns friendly Chinese `fallbackNotice` when disabling or reordering invalidates previous `defaultDualPair` (no longer adjacent in `enabledOrder`) or `defaultSinglePeriod` (no longer enabled), and auto-picks nearest valid pair/period; returns `fallbackNotice == nil` when defaults stay valid.
  - `decodeTolerant(from:)`: nil / empty / corrupt JSON / wrong schema / duplicate or empty arrays / invalid pairs safely fall back to valid normalized values without throwing.
- **Implement (`ios/Contracts/Sources/KlineTrainerContracts/Models/PeriodPaneConfig.swift`):**
  - `DefaultPaneMode`, `PeriodPair`, `PeriodPaneReconcileResult`, `PeriodPaneConfig` matching Spec §3.2.
- **Verify:** `swift test --package-path ios/Contracts --filter PeriodPaneConfigTests`.

### Task 1.3: Session Period/Pane State & Planner (`SessionPeriodState`) + TDD
- **Test First (`ios/Contracts/Tests/KlineTrainerContractsTests/SessionPeriodPlannerTests.swift`):**
  - `PaneDisplayMode` Codable roundtrip (`{"kind":"dual"}` / `{"kind":"single","panel":"upper"}` / `"lower"`).
  - `availableOrder(from:allCandles:)`: filters out periods missing/empty in `allCandles` preserving relative order; v2 dataset (`[.m3, .m15, .m60, .daily, .weekly, .monthly]`) preserves user relative order of remaining periods while dropping `.m1/.m5/.m30`; falls back to `commonPreset` then `allPeriodsSmallToLarge` filtered by `allCandles` if user's custom list becomes completely unavailable.
  - `pairForReturningToDual(currentPeriod:preferredSide:order:)`:
    - Index `0` -> `(order[0], order[1]), .upper` regardless of `preferredSide`.
    - Index `lastIndex` -> `(order[last - 1], order[last]), .lower` regardless of `preferredSide`.
    - Middle index -> honors `preferredSide == .upper` -> `(order[i], order[i+1]), .upper`; `.lower` -> `(order[i-1], order[i]), .lower`.
    - Works identically for custom reversed/shuffled user orders (e.g., large-to-small).
    - `< 2` periods -> returns `nil`.
  - `resolveInitialSessionState(...)` testing all 3 disjoint paths via `isResume: Bool`:
    1. `isResume == false` (fresh): dual mode with available default pair or nearest adjacent fallback; single mode (`.single(.upper)`, `activePanel = .upper`, `singlePaneReturnSide = .upper`, `upper = target`, deterministic `lower` = paired adjacent neighbor from `available` or `available[0]` if 1 period); <2 available forces `.single(.upper)` on sole period.
    2. `isResume == true && savedPending == nil` (legacy v1.19 pending): preserves `(fallbackUpper, fallbackLower)` in `.dual`, adopts `config.enabledOrder` if adjacent, else `commonPreset` if adjacent, else preserves `(fallbackUpper, fallbackLower)` with available `commonPreset` order (unless a fallback period has empty candles, in which case reconciles cleanly).
    3. `isResume == true && savedPending != nil` (D1 pending): restores `periodOrder`, `paneMode`, `activePanel`, `singlePaneReturnSide`; degrades to `.single(.upper)` if `< 2` available; repairs non-adjacent dual pair or empty period gracefully.
  - `stepDual`: exact adjacent pair lookup `(order[i], order[i+1]) == (currentUpper, currentLower)`; boundary `+1`/`-1`, non-adjacent tuple, or empty target candles -> `nil` (no-op); supports arbitrary custom user order (including large→small).
  - `stepSingle`: steps `order[i]` -> `order[i+1]` / `order[i-1]`; boundary/missing -> `nil` (keeps hidden panel determinism tested cleanly).
  - `reconcileAfterOrderChange`: filters to non-empty candles, preserves single/dual invariants and guarantees `(upper, lower)` is an adjacent pair whenever `paneMode == .dual` and `available.count >= 2`.
- **Implement (`ios/Contracts/Sources/KlineTrainerContracts/Models/SessionPeriodState.swift`):**
  - `PaneDisplayMode`, `SessionPeriodPaneState`, `SessionPeriodPlanner` matching Spec §3.3 + §7 deterministic hidden-panel rules.
- **Verify:** `swift test --package-path ios/Contracts --filter SessionPeriodPlannerTests`.

### Task 1.4: Single-Pane Loupe Geometry (`DrawingLoupeGeometry`) + TDD
- **Test First (`ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingLoupeSinglePaneTests.swift`, new suite `DrawingLoupeSinglePaneTests` avoiding collision with existing `Drawing/DrawingLoupeGeometryTests.swift`):**
  - `singlePaneLoupeFrame`:
    - Finger on left (`fingerX < midX`) with `previousCorner == nil` -> `.topRight`.
    - Finger on right (`fingerX >= midX`) with `previousCorner == nil` -> `.topLeft`.
    - Hysteresis deadband (`±20pt` around `midX`): `.topRight` stays `.topRight` at `midX + 19`, switches to `.topLeft` at `midX + 21`; `.topLeft` stays `.topLeft` at `midX - 19`, switches to `.topRight` at `midX - 21`.
    - Nil / non-finite `fingerPointInPanel` -> `.topLeft`.
    - Vertical placement strictly `y >= panelFrame.minY + max(topSafeInset + 4, 28)` and `maxY <= panelFrame.maxY - bottomInset` (zero overlap with B2.5 fused top bar).
    - Degenerate / non-finite frames fail closed to `(.zero, .topLeft)`.
  - `focalPointInPanel(sourceViewport:focalCandleIndex:focalPrice:displayScale:)`: verifies exact coordinate projection against `CoordinateMapper` and fail-closed `nil` on non-finite / non-positive `candleStep`.
  - Verify `buildState` & `buildPendingPolylineState` populate `focalPointInPanel` and `topSafeInset` with backward-compatible default params.
- **Implement (`ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingLoupeGeometry.swift`):**
  - Add `LoupeCorner`, `DrawingLoupeState.focalPointInPanel: CGPoint?` (default `nil`), `topSafeInset: CGFloat` (default `24`), `focalPointInPanel(...)`, and `singlePaneLoupeFrame(...)`.
- **Verify:** `swift test --package-path ios/Contracts --filter "DrawingLoupeGeometryTests|DrawingLoupeSinglePaneTests"`.

### Task 1.5: Drawing & Text-Input Shield Pure Resolution (`DrawingShieldGeometry`) + TDD
- **Test First (`ios/Contracts/Tests/KlineTrainerContractsTests/DrawingShieldGeometryTests.swift`):**
  - `resolveStyleShields`:
    - `stylePanelVisible == false` -> `.clearAll`.
    - `.dual` missing `lowerFrame` or `upperFrame` or `overlayFrame` -> `.pendingAll`.
    - `.dual` with all frames -> panel-local intersection `.rect` on intersecting panel, `.unshielded` on non-intersecting panel.
    - `.single(.upper)` with `lowerFrame == nil` and valid `overlayFrame` + `upperFrame` -> `.resolved(upper: ..., lower: .unshielded)` (no `.pendingAll` deadlock!).
    - `.single(.lower)` with `upperFrame == nil` and valid `overlayFrame` + `lowerFrame` -> `.resolved(upper: .unshielded, lower: ...)`.
  - `resolveTextInputShields`:
    - `showsTextInputBar == false` -> `.clearAll`.
    - `.dual` missing any frame -> `.hold`.
    - `.single(.upper)` / `.single(.lower)` ignoring hidden panel's `nil` frame -> `.resolved(upper: ..., lower: ...)` converting intersecting frame to panel-local coordinates.
- **Implement (`ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingShieldGeometry.swift`):**
  - Use exact codebase enum `DrawingSession.PanelShield` (not nonexistent `PanelShieldState`) matching Spec §3.5 + §7 note 3.
- **Verify:** `swift test --package-path ios/Contracts --filter DrawingShieldGeometryTests`.

### Task 1.6: B2.5 Fused Top-Bar Legend Safe-Band Layout (`IndicatorLegendLayout`) + TDD
- **Test First (`ios/Contracts/Tests/KlineTrainerContractsTests/Indicators/IndicatorLegendFusedTopBarTests.swift`, sibling suite alongside existing `Indicators/IndicatorLegendLayoutTests.swift`):**
  - Existing `.legacyTrailingPeriod` behavior (also verified via existing `IndicatorLegendLayoutTests`) remains 100% unchanged.
  - `.fusedLeadingPeriodTrailingToggle`:
    - Empty items still reserve at least single-row `topBarRect` + `toggleIconRect` (`safeBandHeight >= 18/24`).
    - Row 0 starts past leading period reserve (`minX + 54`) and wraps before trailing toggle reserve (`maxX - 32`); Row 1+ spans `[minX + 6, maxX - 8]`.
    - Overflow (`hasOverflow == true && !isExpanded`) computes non-empty `overflowBadgeRect` covering `"+N"` with hit slop, inside `topBarRect`.
    - Collapsed `topBarRect` equals `(mainFrame.minX, mainFrame.minY, mainFrame.width, safeBandHeight)`; `toggleIconRect` covers top-right `32 x min(safeBandHeight, 24)`.
    - Ultra-compact heights (`mainFrame.height == 40`, `60`, `80`, `92`): uses compact floor (`min(24, max(18, floor(h * 0.45)))`, clamped `<= h - 20`), never drops to `0`; only fails closed to `0` when `height < 40` or `width <= 86`.
- **Implement (`ios/Contracts/Sources/KlineTrainerContracts/Indicators/IndicatorLegendLayout.swift`, `+Wrapping.swift`):**
  - Add `MainLegendTopBarStyle` and defaulted fields `overflowBadgeRect`, `toggleIconRect`, `topBarRect` on `IndicatorLegendData` and `MainLegendBandLayout`.
- **Verify:** `swift test --package-path ios/Contracts --filter "IndicatorLegendLayoutTests|IndicatorLegendFusedTopBarTests"` and full host `swift test --package-path ios/Contracts`.

---

## Slice 2 — Zero-DDL Persistence, Settings, TrainingEngine & Coordinator Integration (Host-Testable)

### Task 2.1: Settings Global Config Model & `SettingsDAOImpl`
- **Test First (`ios/Contracts/Tests/KlineTrainerPersistenceTests/PeriodPanePersistenceTests.swift`, extending `DefaultSettingsDAOTests` invariants):**
  - Fresh DB loads `periodPaneConfig == .default`, row count in `settings` remains exact match (`4`) when saving defaults.
  - Saving custom `periodPaneConfig` persists across DB reopen.
  - Corrupt JSON / invalid values in `settings["period_pane_config"]` decode tolerantly to `.default` without failing financial settings (`commissionRate`, `totalCapital`).
  - `repairAllToDefaults` removes `"period_pane_config"`.
- **Modify:**
  - `ios/Contracts/Sources/KlineTrainerContracts/AppSettings.swift` (`periodPaneConfig: PeriodPaneConfig = .default` in init, stored normalized).
  - `ios/Contracts/Sources/KlineTrainerPersistence/Internal/SettingsDAOImpl.swift` (add `keyPeriodPaneConfig = "period_pane_config"`, load via `decodeTolerant`, delete when `== .default`, delete in `repairAllToDefaults`).
- **Verify:** `swift test --package-path ios/Contracts --filter "DefaultSettingsDAOTests|PeriodPanePersistenceTests"`.

### Task 2.2: Pending Normal & Replay Sidecar Persistence + Atomic Cleanup Symmetry
- **Test First (in `PeriodPanePersistenceTests.swift`):**
  - `PendingTraining` with non-nil `periodPaneState` (custom reversed 9-period order, `.single(.lower)`, `activePanel: .lower`, `singlePaneReturnSide: .lower`) roundtrips atomically through `PendingTrainingRepositoryImpl` without SQLite DDL changes (`PRAGMA user_version == 10`).
  - Updating `PendingTraining` to `periodPaneState: nil` or `clearPending` deletes `"pending_training_period_state"`.
  - `PendingReplay` with `periodPaneState` roundtrips atomically through `PendingReplayRepositoryImpl`; `clearReplay`, `clearReplay(ifRecordId:)`, `DefaultAppDB.clearPendingSlots`, and `EpochRepositoryImpl.deleteArchivedEpoch` cleanly remove `"pending_replay_period_state"` / `"pending_training_period_state"`.
  - Mismatched `sessionKey` / `(recordId, startedAt)` or corrupted sidecar JSON safely falls back to `periodPaneState == nil` without throwing `.dbCorrupted`.
  - Unknown sidecar keys never affect `SettingsDAOImpl.loadSettings`.
- **Modify:**
  - `ios/Contracts/Sources/KlineTrainerContracts/AppState.swift` (`public var periodPaneState: SessionPeriodPaneState? = nil` on `PendingTraining` & `PendingReplay`, including `init`s and explicit `Codable` `CodingKeys` + `encode`/`init(from:)`).
  - `ios/Contracts/Sources/KlineTrainerPersistence/DefaultAppDB.swift` (`clearPendingSlots` both overloads)
  - `ios/Contracts/Sources/KlineTrainerPersistence/Internal/PendingTrainingRepositoryImpl.swift`
  - `ios/Contracts/Sources/KlineTrainerPersistence/Internal/PendingReplayRepositoryImpl.swift`
  - `ios/Contracts/Sources/KlineTrainerPersistence/Internal/EpochRepositoryImpl.swift` (`deleteArchivedEpoch`: check `db.changesCount > 0` right after `DELETE FROM pending_replay ...` to delete `"pending_replay_period_state"`, preserving the existing trailing `guard db.changesCount == 1` on the epoch-row `DELETE` undisturbed)
- **Verify:** `swift test --package-path ios/Contracts --filter "M01MatrixSyncGuardTests|UserVersionAssertionGuardTests|PeriodPanePersistenceTests|PendingReplayPersistenceTests|DefaultPendingTrainingRepositoryTests"`.

### Task 2.3: `TrainingEngine` Custom Order, Single/Dual Toggle, Active Panel & Single-Pane Drawing State + TDD
- **Test First (`ios/Contracts/Tests/KlineTrainerContractsTests/TrainingEnginePeriodPaneTests.swift`):**
  - `togglePaneMode(.upper)` / `togglePaneMode(.lower)` switches `.dual` -> `.single(side)`, sets `activePanel = side` and `singlePaneReturnSide = side`, bumps `periodStateRevision`, preserves existing D31 pending drawing anchors.
  - Returning to `.dual` after single-pane vertical swipes pairs current visible period with adjacent neighbor respecting `singlePaneReturnSide` and index `0` / `lastIndex` clamping, setting `activePanel` to the landed panel.
  - When only 1 non-empty period exists in `allCandles`, `togglePaneMode` returns `.stayedSingleOnlyOnePeriod` and keeps `.single(.upper)`.
  - `switchPeriodCombo` follows custom order `(order[i], order[i+1])` (including `大→小` where `upper > lower`) in `.dual`, and `order[i]` in `.single(visiblePanel)`; boundary / non-adjacent no-op preserves D31 pending anchors; real transition clears pending anchors and re-arms visible panel(s).
  - `applySessionPeriodOrder` and `resetSessionPeriodOrderToGlobal` live-update session order, filter missing v2 periods, reconcile dual pairs, and never touch any global config store.
  - `stepReviewForward`: in `.single(visiblePanel)`, steps strictly on `visiblePanel` (never silently advances hidden panel); in `.dual`, preserves fallback-to-other-panel behavior.
  - Drawing mode single-pane lifecycle: `beginDrawingSession` succeeds in `.single(.upper)` when only `.upper` has non-zero `renderBounds`; toggling `.single` -> `.dual` while `drawingSession.drawingModeActive` is true automatically arms newly mounted hidden panel inside `recordRenderBounds(_ bounds: CGRect, panel: PanelId)`.
- **Modify:** `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingEngine.swift` (and check callers of `TrainingEngine.make` / `init` to ensure defaulted parameters preserve 100% compatibility).
- **Verify:** `swift test --package-path ios/Contracts --filter TrainingEnginePeriodPaneTests`.

### Task 2.4: `TrainingSessionCoordinator` Snapshot Isolation, Replay Baseline & Resume + TDD
- **Test First (`ios/Contracts/Tests/KlineTrainerPersistenceTests/SessionPeriodCoordinatorIntegrationTests.swift`):**
  - Starting new normal/replay session snapshots `settings.periodPaneConfig`; mutating global settings mid-session does NOT alter running engine's `sessionPeriodOrder` or `paneMode`.
  - Editing order + toggling single-pane in-session (`applySessionPeriodOrder`, `togglePaneMode`) + `saveProgress` / `saveReplayProgress` leaves `settings.periodPaneConfig` completely untouched!
  - Quitting & resuming via `resumePending` / `resumePendingReplay` restores exact `sessionPeriodOrder`, `paneMode`, `activePanel`, and `singlePaneReturnSide`.
  - Finishing session (`finalize`) and starting a fresh session initializes cleanly from global `settings.periodPaneConfig` without leaking prior session's custom order/mode.
  - Resuming a legacy v1.19 pending record (`periodPaneState == nil`) restores gracefully in `.dual`.
  - Loading a v2 cached training set (`[.m3, .m15, .m60, .daily, .weekly, .monthly]`) with all 9 periods enabled in global config filters out `.m1/.m5/.m30` without crashing and maintains user relative order.
  - `ReplayBaseline` detects changes in `engine.sessionPeriodPaneState` on fresh replay.
- **Modify:**
  - `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator+Epochs.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator+Replay.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator+Review.swift`
- **Verify:** `swift test --package-path ios/Contracts` (entire host package, all green!).

---

## Slice 3 — UIKit Render, Gesture Routing & SwiftUI Thin Shells (Catalyst + iOS Verification)

### Task 3.1: Fused Top Bar Render (`RenderStateBuilder` & `KLineView`)
- **Modify:**
  - `ios/Contracts/Sources/KlineTrainerContracts/Render/RenderStateBuilder.swift` & `RenderStateBuilder+Indicators.swift`: add `topBarStyle: MainLegendTopBarStyle = .legacyTrailingPeriod` parameter and forward to `IndicatorLegendLayout.build(...)`.
  - `ios/Contracts/Sources/KlineTrainerContracts/Render/KLineView.swift`, `KLineView+IndicatorLegend.swift`, `KLineView+AxisGrid.swift`:
    - Add `showsFusedTopBar: Bool = false`, `paneDisplayMode: PaneDisplayMode = .dual`, `isPanelActive: Bool = false`.
    - When `showsFusedTopBar`: skip legacy floating `drawPeriodLabel` corner badge; draw fused header background + `0.5pt` hairline border inside `legend.topBarRect`, leading period pill at `minX + 6`, and centered Unicode `"⤢"` (`.dual`) / `"⤡"` (`.single`) via `NSAttributedString` inside `legend.toggleIconRect`.
- **Verify:** Host build + inspect existing `IndicatorLegendLayoutTests` remain green.

### Task 3.2: Gesture Arbiter & Chart Container Tap Routing + UIKit Tests
- **Modify:**
  - `ios/Contracts/Sources/KlineTrainerContracts/ChartEngine/ChartGestureArbiter.swift`: add `public var onNonDrawingTap: (() -> Void)?` invoked in `.noop` branch when `!crosshairMode`, `!drawingMode`, remote crosshair exit did not consume, and `onHandleLegendTap` returned `false`.
  - `ios/Contracts/Sources/KlineTrainerContracts/Render/ChartContainerView.swift` & `ChartContainerView+Legend.swift`:
    - Add optional `onTogglePane: (() -> Void)? = nil` and `onActivatePanel: (() -> Void)? = nil` (default `nil`).
    - Pass `topBarStyle: onTogglePane != nil ? .fusedLeadingPeriodTrailingToggle : .legacyTrailingPeriod` to `RenderStateBuilder.make`, and sync `KLineView.showsFusedTopBar`, `paneDisplayMode`, `isPanelActive`.
    - Implement Spec §4.3 legend/top-bar tap routing (expanded `toggleIconRect` collapses+toggles, expanded hitRect collapses, collapsed `+N` expands drawer, collapsed anywhere in `topBarRect` invokes `onTogglePane?()` and consumes tap cleanly even in drawing mode!).
    - Guard `ChartContainerView.Coordinator.forwardLowerPanelTopTapIfNeeded(at:view:viewport:)` (`DrawingEdgeTapPolicy.forwardedLowerPanelTopPoint`) to run ONLY when `engine.paneMode == .dual`.
    - Pass `topSafeInset: max(24, view.renderState.indicatorLegend?.mainSafeBandHeight ?? 24)` when building `DrawingLoupeState` in `syncLoupeForResolvedDrag` & `syncLoupeForResolvedPendingDrag` & initial drag loupe helpers.
- **Test First / Add (`ios/Contracts/Tests/KlineTrainerContractsTests/Render/FusedTopBarUIKitTests.swift`, `#if canImport(UIKit)`):**
  - Tap on top bar invokes `onTogglePane` and consumes tap without dropping drawing anchor.
  - Tap on `+N` overflow badge expands drawer instead of toggling pane; tap on `toggleIconRect` while expanded collapses + toggles.
  - Tap on inactive chart body in `.dual` non-drawing mode fires `onActivatePanel`.
- **Verify:** Run Mac Catalyst `xcodebuild test`.

### Task 3.3: Single-Pane Loupe Host View (`DrawingLoupeView`)
- **Modify:** `ios/Contracts/Sources/KlineTrainerContracts/Render/DrawingLoupeView.swift`
  - Accept `paneMode: PaneDisplayMode = .dual` on `DrawingLoupeHostView`.
  - Track `previousSinglePaneCorner: LoupeCorner?` on Coordinator; in `.dual`, use `loupeFrame`; in `.single(visiblePanel)`, pick visible panel frame and call `DrawingLoupeLayout.singlePaneLoupeFrame(...)` with `state.focalPointInPanel` and `state.topSafeInset`. Reset `previousSinglePaneCorner = nil` whenever `state == nil` or `.dual`.

### Task 3.4: Single-Pane Bottom Bars (`TradeActionBar`, `ReviewControlBar`)
- **Modify:**
  - `ios/Contracts/Sources/KlineTrainerContracts/UI/TradeActionBar.swift`: add `paneMode: PaneDisplayMode = .dual`. In `.dual`, render 2-segment `Picker`; in `.single(visiblePanel)`, render static period pill showing `(visiblePanel == .upper ? upperPeriod : lowerPeriod).shortLabel` (non-selectable, never exposing hidden panel's period). Keep `.frame(height: BottomBarMetrics.height)` intact.
  - `ios/Contracts/Sources/KlineTrainerContracts/UI/ReviewControlBar.swift`: mirror exact same `paneMode: PaneDisplayMode = .dual` behavior and keep `.frame(height: BottomBarMetrics.height)`.

### Task 3.5: `TrainingView` & `ChartPanelsContainer` Integration
- **Modify:** `ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingView.swift` (inspect top bar & `onChange` lines first before editing!)
  - Replace local `@State private var activePanel` with direct binding to `engine.activePanel` (`setActivePanel`).
  - Add top bar `clock` icon button (`accessibilityLabel("本局周期")`, `accessibilityIdentifier("trainingPeriodButton")`), hidden when `isDrawingActive` is true, presenting `TrainingPeriodQuickSheet`.
  - Update `ChartPanelsContainer` to render `.dual`, `.single(.upper)`, or `.single(.lower)` and pass `paneMode: engine.paneMode` to `DrawingLoupeHostView` and `TradeActionBar` / `ReviewControlBar`.
  - Wire `ChartContainerView` `onTogglePane` (`engine.togglePaneMode(for: panel)` with Toast `"当前训练集仅 1 个可用周期，保持单屏显示"` on `.stayedSingleOnlyOnePeriod`) and `onActivatePanel` (`engine.setActivePanel(panel)`).
  - Adapt `topBarDrawingEdgeOverlay` target panel (`engine.paneMode == .single(.lower) ? .lower : .upper`).
  - Delegate `ChartPanelsContainer.refreshShields()` and `refreshTextInputShields()` to `DrawingShieldGeometry.resolveStyleShields` / `resolveTextInputShields`.
  - Split `.onChange(of: engine.paneMode)` cleanly into two handlers (placed strictly outside `drawingModeActive ..< typeRowExpanded`):
    1. On `TrainingView`: unconditionally set `tradeStrip = nil`, `drawingSettingsPresented = false`, clear `crosshairOwner` if pointing to hidden panel, call `lifecycle.autosave(immediate: true)`.
    2. On `ChartPanelsContainer`: clear newly hidden panel's cached frame (`lowerPanelChartFrame = nil` / `upperPanelChartFrame = nil`), immediately call `refreshShields()` and `refreshTextInputShields()`.
  - Add `.onChange(of: engine.periodStateRevision)` on `TrainingView` (outside guarded slice) calling `lifecycle.autosave(immediate: false)`.

### Task 3.6: Global Settings & In-Session Quick Sheet (`SettingsPanel`, `SettingsPeriodPaneView`, `TrainingPeriodQuickSheet`)
- **Pure Helpers + TDD (`ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsPeriodPaneView.swift` + `Tests/.../SettingsPeriodPaneContentTests.swift`):**
  - Pure `SettingsPeriodPaneContent` (summary subtitle formatter like `"双屏 · 60分 / 日线"` / `"单屏 · 日线"`, disabled/enabled ordering helpers, adjacent pair label formatter `"60分 / 日线"`).
- **Modify:**
  - `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsRoute.swift`: add `case periodPane`.
  - `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsPanel.swift`: add `NavigationLink(value: SettingsRoute.periodPane)` in `appearanceSection` showing `"周期与单双屏"` + summary subtitle, route `.periodPane` -> `SettingsPeriodPaneView(...)`.
- **Create:**
  - `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsPeriodPaneView.swift`: strictly **2 `Section`s** (`周期启用与顺序` with quick presets `小→大`, `大→小`, `全 9 周期`, `常用预设` + always-ready `editMode` drag handles + min-2 Toast; `开局默认形态与周期` with 2-option segmented picker `双屏（推荐）` | `单屏` + adjacent pair / single period Picker + auto-fallback Toast), no extra preview card.
  - `ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingPeriodQuickSheet.swift`: sheet titled `本局周期设置`, subtitle `仅本局生效 · 不影响全局`, top-left `恢复全局` button calling `engine.resetSessionPeriodOrderToGlobal(globalConfig)`, top-right `完成` button calling `dismiss()`, quick presets, enabled/disabled available periods with drag reorder (`onMove`), unavailable periods disabled with `"当前训练组无数据"`, `.onDisappear` flushing `onFlushAutosave()`.

---

## Slice 4 — Full Verification, Engineering Quality, Independent Pre-PR Review & Delivery

1. Run all 4 required checks from **Verification Commands Reference** after the final code edit:
   - `swift test --package-path ios/Contracts`
   - Mac Catalyst `xcodebuild test` + `bash .github/scripts/catalyst-gate.sh /tmp/catalyst-build.log` (clean up `/tmp/catalyst*` and `/tmp/derived` afterward or inspect cleanly)
   - iOS Simulator `xcodebuild build` (`BUILD SUCCEEDED`)
   - `pytest backend/tests/test_frozen_contract_texts.py`
2. Apply `engineering-quality` checklist over `git diff origin/main` (verify no duplicated logic, clean helper cohesion, file lengths respected, zero unused code/imports, zero blind-test leaks).
3. Commit changes cleanly on `feat/d1-dual-single-pane-periods` (excluding any untracked mockup files if not already tracked — and verify `git status` is clean before Pre-PR review).
4. Run Independent L2 Pre-PR Review via OMP (`review-routing`, tied to `FINAL_SHA`), fix any blocking findings, re-verify tests if touched, and update `FINAL_SHA`.
5. Push branch, create PR on GitHub with Pre-PR Review Record & `FINAL_SHA`, confirm all 4 required CI checks pass green, and present the final response with clickable `file://` links + complete non-programmer Chinese acceptance checklist (covering all user delivery checklist scenarios).

---

## Plan Review Record

- **Review Stage:** Implementation Plan Review (`docs/superpowers/plans/2026-12-07-d1-dual-single-pane-periods.md`)
- **Tier:** L2
- **Round 1 (`2026-12-07`):**
  - Reviewer requested: OMP / `opencode-go` / `glm-5.3` / `high`
  - Runtime observed: `opencode-go/glm-5.3`, 61 read-only tool calls, `exit=0`, `stopReason=stop`, 0 errors
  - Outcome: `CHANGES_REQUIRED` (Rounds: `1 / 3 / 6`; 2 Major + 2 Minor mechanical path/test-suite collision/symbol fixes)
- **Round 2 (`2026-12-07`):**
  - Reviewer requested: OMP / `opencode-go` / `glm-5.3` / `high`
  - Runtime observed: `opencode-go/glm-5.3`, 9 read-only tool calls, `exit=0`, `stopReason=stop`, 0 errors
  - Outcome: **`PASS`** (Rounds: `2 / 3 / 6`; all Round 1 findings verified closed against actual local codebase; 0 remaining blockers).
