# Drawing Tools P4.1 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans (selected per `workflow-routing` §4 because Tasks 1–7 share tightly coupled types across `KlineTrainerContracts` and incremental SwiftPM builds). Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Implement Track A iOS Drawing Tools P4.1: configurable OHLC price snapping (`H`/`L`/`O`/`C`), bottom bar 🔒 simplification + `⚙️` settings popover with live loupe magnification preview (`1.5x–3.5x`), Home global defaults persistence & in-game isolation, and smooth loupe dragging (`1.5pt` vertical micro-deadzone + continuous follow + continuous floating-point horizontal focal tracking).

**Architecture:** Pure-Swift contracts in `KlineTrainerContracts` extend `DrawingDragSnap`, `DrawingNodeDrag`, `DrawingLoupeGeometry`, `DrawingSession`, `DrawingEditRouter`, and `DrawingGlobalDefaults` without SQLite schema or `CONTRACT_VERSION` changes. A shared pure-value SwiftUI `DrawingSnapLoupeControlsView` serves both the in-game `DrawingSettingsPopover` (wired to `DrawingEditRouter`, never writing `SettingsStore`) and Home `SettingsDrawingDefaultsView` (wired to `applyDraftChange`), while `#if canImport(UIKit)` `DrawingLoupePreviewView` reuses `DrawingLoupeCanvasView` fed by `@ObservationIgnored` `DrawingSession.LoupePreviewSource`.

**Tech Stack:** Swift 6 / SwiftPM (`ios/Contracts`), SwiftUI + UIKit (`#if canImport(UIKit)`), Swift Testing + XCTest, GRDB SQLite (`SettingsDAOImpl`), Mac Catalyst & iOS Simulator `xcodebuild`.

**Spec:** [`docs/superpowers/specs/2026-12-05-drawing-tools-P4-1-snap-loupe-settings-design.md`](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/确认项目进度-2/docs/superpowers/specs/2026-12-05-drawing-tools-P4-1-snap-loupe-settings-design.md) (D197–D202, L2 Spec Review PASS, user approved).

## Global Constraints

- Zero SQLite schema migration (`PRAGMA user_version == 8`) and zero `CONTRACT_VERSION` change (`"1.17"`).
- Zero `Sources/` compiler warnings (`catalyst-gate.sh` G4).
- Hard isolation ban list (do NOT modify): `HomeView.swift`, `HomeAssetCardView.swift`, `HomeContent.swift`, `AppRootView.swift`, `AppRouter*.swift`, `RecordRepository*`, `Analytics*`, `APIClient*`, `AppConfig.swift`, `AppContainer.swift`, `Settlement*`, `backend/**`, `docs/runbooks/**`, `.github/workflows/**`.
- Zero `public func` mutators on `DrawingSession` (`DrawingSessionSourceGuardTests`).
- Zero `if` inside `.onChange(of: engine.drawingSession.drawingModeActive)` (`TrainingViewShellSourceGuardTests`).
- Zero duplicate `.onChange` handlers in `TrainingView.swift`: modify the 5 existing handlers in-place + add 1 line inside the existing `isPolylineDraftActive` handler (`DrawingStylePanelSourceGuardTests`).
- Keep `SettingsDrawingDefaultsView.swift` isolated from `KLineView`, `TrainingEngine`, and `RenderStateBuilder`, and retain `SettingsRowBadge(systemName: "magnet", color: HomeSurfaceTheme.lossColor(for: colorScheme))` + `"吸附与放大镜"` (`SettingsDrawingDefaultsSourceGuardTests`).
- Build cadence across commits: Host `swift test` compiles and passes at every task commit (Tasks 1–7); Mac Catalyst / iOS Simulator builds are intentionally broken on intermediate commits for Tasks 2–4 (while `#if canImport(UIKit)` files `DrawingLoupeView.swift` and `TrainingView.swift` await Tasks 4 & 5) and are fully compiled and gated in Task 7.

## Review Focus

1. **Non-finite / out-of-range magnification & corrupted JSON resilience:** `normalizedLoupeMagnification` receives `NaN`, `Inf`, `0`, `1.49`, `3.51` → falls back to `2.2` / clamps to `[1.5, 3.5]`; old P6 JSON missing keys and corrupted `snapTargets` / `loupeMagnification` (`true`, `"2.5"`, `0`/`1`, non-dictionary) decode cleanly without breaking `SettingsStore` — pinned in Task 1 & Task 3.
2. **Dead-zone boundary & D134d bit-exactness:** `|dy| == 1.5` returns exact `0`, `dy == 1.51` starts smoothly at `0.01`, `translation.y == 0 && snapEnabled == true` keeps `base.price` bit-exact and `snapMatch == nil`, `translation == .zero` has zero write drift — pinned in Task 1.
3. **Coincident OHLC & decoupled master/sub-toggle state:** One-line bar / doji (`H == L == O == C`) breaks ties strictly `H > L > C > O`; `snapEnabled == true && snapTargets == .none` returns `nil` without auto-flipping `snapEnabled` — pinned in Task 1.
4. **Degenerate / empty render state & preview fallback:** Empty `visibleCandles` or zero bounds clears `previewSource` to `nil`; `previewSource(for: .upper)` falls back to `.lower`; `buildPreviewState` falls back cleanly to 16-candle deterministic `previewFallbackCandles` — pinned in Task 2 & Task 4.
5. **In-game isolation & drag gate:** In-game edits via `DrawingEditRouter.setSnapEnabled` / `setSnapTargets` / `setLoupeMagnification` never mutate `SettingsStore.settings.drawingGlobalDefaults`, and all 3 return `false` while `nodeDragInFlight` is `true` — pinned in Task 2 & Task 3.

---

## File Structure Map

| Action | File | Responsibility |
|---|---|---|
| Modify | `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingDragSnap.swift` | Extend `DrawingSnapKind` (`high/low/open/close`), add `DrawingSnapTargets`, `normalizedLoupeMagnification`, `smoothedVerticalTranslation`, `nearestPriceSnap`; delete `quantizeVerticalTranslation`, `nearestHighLowSnap` (Task 1) and `verticalGridStepPt` (Task 2 alongside `DrawingLoupeLayout`) |
| Modify | `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingNodeDrag.swift` | Add `snapTargets: DrawingSnapTargets = .all` to `resolvePayload`, use `smoothedVerticalTranslation`, adjust `candidatePoint` y-offset, compute continuous `focalCandleIndex` |
| Modify | `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingLoupeGeometry.swift` | Delete `verticalGridStepPt(magnification:)`, add `visualHorizontalGridStepPt = 24.0`, extend `DrawingLoupeState`, add `magnification` param to `buildState`, add `buildPreviewState` + `previewFallbackCandles` |
| Modify | `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingSession.swift` | Add `LoupePreviewSource`, `@ObservationIgnored previewSources`, `snapTargets`, `loupeMagnification`, `seedGlobalDefaults`, internal mutators & cleanup |
| Modify | `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingEditRouter.swift` | Rename `snapToggleEnabled` → `drawingSettingsEnabled`; add `setSnapTargets`, `setLoupeMagnification` with `nodeDragInFlight` gate |
| Modify | `ios/Contracts/Sources/KlineTrainerContracts/Models/DrawingGlobalDefaults.swift` | Add `snapTargets` & `loupeMagnification`, normalization, `resetAll`, `settingsRowSummary`, tolerant JSON codec (`decodeStrictFiniteDouble`) |
| Modify | `ios/Contracts/Sources/KlineTrainerContracts/Render/DrawingLoupeView.swift` | Soft `24pt` horizontal grid, preview-safe `drawDrawings`/`drawFocusOverlay`/`drawHeaderPills`, add `#if canImport(UIKit)` `DrawingLoupePreviewView` |
| Modify | `ios/Contracts/Sources/KlineTrainerContracts/Render/ChartContainerView.swift` | Publish/clear `previewSource` in `rebuildRenderState`; pass `session.snapTargets` in all 3 `handleNodeDrag` `resolvePayload` sites & `session.loupeMagnification` in `syncLoupeForResolvedDrag` |
| Delete | `ios/Contracts/Sources/KlineTrainerContracts/UI/DrawingSnapPopover.swift` | Remove old single-toggle lock-long-press popover |
| Create | `ios/Contracts/Sources/KlineTrainerContracts/UI/DrawingSnapLoupeControlsView.swift` | Shared pure-value SwiftUI panel (master toggle, OHLC toggles + Decision 3A hint, magnification slider, `#if canImport(UIKit)` preview) |
| Create | `ios/Contracts/Sources/KlineTrainerContracts/UI/DrawingSettingsPopover.swift` | `#if canImport(UIKit)` in-game floating card over bottom bar with full-screen tap-to-dismiss scrim and `"仅本局生效"` badge |
| Modify | `ios/Contracts/Sources/KlineTrainerContracts/UI/DrawingModeBar.swift` | Remove lock long-press & `snapToggleEnabled`/`suppressNextLockTap`; restore pure 🔒; append trailing `⚙️` (`gearshape`) with `settingsEnabled`/`onToggleSettings` |
| Modify | `ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingView.swift` | Replace `snapMenuPresented` with `drawingSettingsPresented`; wire `⚙️` & `DrawingSettingsPopover`; update 5 `.onChange` handlers in-place + add 1 line in `isPolylineDraftActive` handler |
| Modify | `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsDrawingDefaultsView.swift` | Add `snapAndLoupeCard` inside `ScrollView`, simplify `dockedBottomBar` to `Divider() + toolSelectorGrid`, update reset copy |
| Modify | 9 Test files + 5 Baseline/Fixture/Acceptance files | Update unit/integration/source guard tests, regenerate Catalyst baselines & fixtures, update `catalyst-gate.test.sh` & acceptance doc |

---

### Task 1: OHLC Snap, `H > L > C > O` Tie-Break, Magnification Normalization & Smooth Drag

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingDragSnap.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingNodeDrag.swift`
- Test: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingDragSnapTests.swift`

**Interfaces:**
- Produces in `DrawingDragSnap.swift`:
  - `public enum DrawingSnapKind: String, CaseIterable, Equatable, Sendable { case high, low, open, close }` (`shortTag`, `tieBreakRank`)
  - `public struct DrawingSnapTargets: Equatable, Sendable` (`high`, `low`, `open`, `close`, `.all`, `.none`, `isEmpty`, `contains(_:)`, `set(_:enabled:)`, `compactTag`)
  - Constants: `snapRadiusPt = 12.0`, `verticalDeadZonePt = 1.5`, `defaultLoupeMagnification = 2.2`, `loupeMagnificationRange = 1.5...3.5`, `loupeMagnificationStep = 0.1`, compat alias `loupeMagnification = defaultLoupeMagnification`
  - `public static func normalizedLoupeMagnification(_ value: CGFloat) -> CGFloat`
  - `public static func smoothedVerticalTranslation(_ dy: CGFloat, deadZonePt: CGFloat = verticalDeadZonePt) -> CGFloat`
  - `public static func nearestPriceSnap(targetPoint:visibleCandles:startIndex:mapper:targets:thresholdPt:) -> DrawingSnapMatch?`
  - **Deleted symbols (Task 1):** `quantizeVerticalTranslation(_:stepPt:)`, `nearestHighLowSnap(...)` (`verticalGridStepPt` is temporarily kept until Task 2 deletes its caller `DrawingLoupeLayout.verticalGridStepPt(magnification:)`, keeping Task 1 Host build green)
- Produces in `DrawingNodeDrag.swift`:
  - `static func resolvePayload(..., snapEnabled: Bool, snapTargets: DrawingSnapTargets = .all) -> ResolvedNodeDrag?`

- [ ] **Step 1: Update existing assertions and add failing TDD tests in `DrawingDragSnapTests.swift`**

Revise/replace the P4 assertions that tested deleted P4 symbols/behavior:
  - Replace `verticalQuantizationSteps` with `smoothedVerticalTranslationDeadZoneAndContinuousFollow`: assert `smoothedVerticalTranslation(0) == 0`, `smoothedVerticalTranslation(1.5) == 0`, `smoothedVerticalTranslation(-1.5) == 0`, `abs(smoothedVerticalTranslation(1.51) - 0.01) < 1e-6`, `smoothedVerticalTranslation(10) == 8.5`, `smoothedVerticalTranslation(-10) == -8.5`, `.nan`/`.infinity` → `0`.
  - Upgrade `highLowSnapRadiusAndBadge` → `ohlcSnapEnabledTargetsAndBadges`: verify `.all` hits `O`/`C`/`H`/`L` with `"吸附 H/L/O/C %.2f"`, toggling individual bits skips disabled prices, `.none` returns `nil`.
  - Upgrade `deterministicTieBreak`: coincident `H == L == O == C` breaks strictly `H > L > C > O`; different candle indices still prefer smaller `candleIndex`.
  - Migrate `snapFailClosedBounds` from `nearestHighLowSnap` to `nearestPriceSnap`.
  - Update `verticalQuantizedStepIsLinearWithoutRoundtripDrift` to verify linear post-deadzone vertical displacement without roundtrip drift and D134d bit-exact preservation for `|dy| <= 1.5` & `dy == 0`.
  - Update unsnapped `focalCandleIndex` assertions (`:313`, `:350`, `:444`) to check continuous floating-point progression while verifying snapped `focalCandleIndex` locks onto `Double(match.candleIndex)`.
  - Add new tests for `DrawingSnapTargets` (`compactTag`, `isEmpty`, `set(_:enabled:)`), `normalizedLoupeMagnification` (`NaN`/`Inf`/`0`/`1.49`→`1.5`/`3.51`→`3.5`/`2.24`→`2.2`/`2.26`→`2.3`), `resolvePayload` with `snapTargets: .none` + `snapEnabled: true`, and `.cycle` continuous horizontal focal tracking.

- [ ] **Step 2: Run tests to verify failure**

Run: `cd ios/Contracts && swift test --filter DrawingDragSnapTests`
Expected: FAIL (missing `DrawingSnapTargets`, `.open`/`.close`, `smoothedVerticalTranslation`, `nearestPriceSnap`, `normalizedLoupeMagnification`, and `snapTargets` parameter).

- [ ] **Step 3: Implement `DrawingDragSnap.swift` per D197.1–D197.3**

Extend `DrawingSnapKind`, add `DrawingSnapTargets` & magnification normalization/constants, implement `smoothedVerticalTranslation` and `nearestPriceSnap` (with `kind.tieBreakRank` in `isBetterCandidate`), and **delete** `quantizeVerticalTranslation` and `nearestHighLowSnap` (defer `verticalGridStepPt` removal to Task 2 so `DrawingLoupeGeometry.swift` keeps compiling on Host).

- [ ] **Step 4: Implement `DrawingNodeDrag.resolvePayload` updates in `DrawingNodeDrag.swift` per D197.4**

Add `snapTargets: DrawingSnapTargets = .all`, compute `effectiveY = DrawingDragSnap.smoothedVerticalTranslation(translation.y)`, gate `allowSnap = snapEnabled && !snapTargets.isEmpty && effectiveY != 0`, center `candidatePoint.y` at `mapper.priceToY(basePrice) + effectiveY`, add private `continuousFocalIndex(baseX:rawTranslationX:mapper:)` helper, update all `NodeDragMode` branches (including `.horizontal` price-only snap with focal lock on `Double(finalMatch!.candleIndex)` and `.cycle` continuous `focalCandleIndex`), keeping D134d & D137 fail-closed invariants.

- [ ] **Step 5: Run tests to verify pass**

Run: `cd ios/Contracts && swift test --filter "DrawingDragSnapTests|DrawingNodeDragGeometryTests"`
Expected: PASS (0 failures).

- [ ] **Step 6: Commit Task 1**

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingDragSnap.swift \
  ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingNodeDrag.swift \
  ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingDragSnapTests.swift
git commit -m "feat(drawing): upgrade OHLC snap, tie-break priority, and smooth drag focus"
```

---

### Task 2: Dynamic Loupe Magnification, Preview State Builder, `DrawingSession`, `DrawingEditRouter` & G14 Guard

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingDragSnap.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingLoupeGeometry.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingSession.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingEditRouter.swift`
- Test: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingLoupeGeometryTests.swift`
- Test: `ios/Contracts/Tests/KlineTrainerContractsTests/ChartEngine/NodeDragSourceGuardTests.swift`

**Interfaces:**
- Consumes: `DrawingSnapTargets`, `DrawingDragSnap.defaultLoupeMagnification`, `DrawingDragSnap.normalizedLoupeMagnification` (Task 1).
- Deleted in `DrawingDragSnap.swift`: `verticalGridStepPt`.
- Produces in `DrawingLoupeGeometry.swift`:
  - `DrawingLoupeState`: `draggingDrawingID: DrawingID?`, `headerTitle: String` (default `"局部放大"`), `trailingBadgeText: String?` (default `nil`)
  - `DrawingLoupeLayout.visualHorizontalGridStepPt: CGFloat = 24.0` (**Deleted:** `verticalGridStepPt(magnification:)`)
  - `DrawingLoupeLayout.buildState(..., magnification: CGFloat = DrawingDragSnap.defaultLoupeMagnification) -> DrawingLoupeState?`
  - `DrawingLoupeLayout.buildPreviewState(scheme:magnification:sourceViewport:visibleCandles:displayScale:) -> DrawingLoupeState` and `previewFallbackCandles` (16 candles)
- Produces in `DrawingSession.swift`:
  - `public struct LoupePreviewSource: Equatable, Sendable { public let viewport: ChartViewport; public let visibleCandles: ArraySlice<KLineCandle>; public let displayScale: CGFloat }`
  - `public private(set) var snapTargets: DrawingSnapTargets = .all`
  - `public private(set) var loupeMagnification: CGFloat = DrawingDragSnap.defaultLoupeMagnification`
  - `public init(snapEnabled: Bool = true, snapTargets: DrawingSnapTargets = .all, loupeMagnification: CGFloat = DrawingDragSnap.defaultLoupeMagnification)`
  - Internal mutators (never `public`): `func setSnapTargets(_:)`, `func setLoupeMagnification(_:)`, `func setPreviewSource(_:panel:)`, `func previewSource(for:) -> LoupePreviewSource?`
- Produces in `DrawingEditRouter.swift`:
  - Renamed: `static func drawingSettingsEnabled(engine: TrainingEngine) -> Bool`
  - New: `@discardableResult static func setSnapTargets(_ targets: DrawingSnapTargets, engine: TrainingEngine) -> Bool`
  - New: `@discardableResult static func setLoupeMagnification(_ magnification: CGFloat, engine: TrainingEngine) -> Bool`

- [ ] **Step 1: Update `DrawingLoupeGeometryTests.swift` & `NodeDragSourceGuardTests.swift` G14 expectation first (Red)**

In `DrawingLoupeGeometryTests.swift`:
  - Update `:188-208` from `DrawingEditRouter.snapToggleEnabled` to `DrawingEditRouter.drawingSettingsEnabled` plus drag-blocked checks for `setSnapTargets` and `setLoupeMagnification`.
  - Extend `sessionSnapInitObserverAndCleanup` to assert `previewSource(for:)` is populated by `setPreviewSource` and cleared to `nil` by both `deactivate()` and `restoreDrawingSessionAfterPeriodChange()`.
  - Add tests: `visualHorizontalGridStepPt == 24.0`; `buildState(..., magnification: 3.1)` normalizes and propagates to `state.magnification` and `zoomedMapper`; `buildPreviewState` with valid visible candles uses `sourceViewport`/`visibleCandles` and focuses `visibleCandles.count - 3`, while `nil`/empty/degenerate viewport falls back to `previewFallbackCandles` (`headerTitle == "放大预览"`, `trailingBadgeText == "3.1x"`, `draggingDrawingID == nil`, `drawings.isEmpty`, `snapMatch == nil`); `DrawingSession` `previewSource(for:)` prefers target panel and falls back to the other panel, and `setLoupeMagnification` clamps/normalizes.
In `NodeDragSourceGuardTests.swift` G14:
  - Update `engineWriteAPILiterals` with `"session.setSnapTargets("` and `"session.setLoupeMagnification("`.
  - Update `writes` set (`11 → 13`, adding `"setSnapTargets"`, `"setLoupeMagnification"`) and `enabled` set (`7 → 7`, replacing `"snapToggleEnabled"` with `"drawingSettingsEnabled"`).

- [ ] **Step 2: Run tests to verify failure**

Run: `cd ios/Contracts && swift test --filter "DrawingLoupeGeometryTests|NodeDragSourceGuardTests"`
Expected: FAIL (missing `visualHorizontalGridStepPt`, `buildPreviewState`, `LoupePreviewSource`, `drawingSettingsEnabled`, `setSnapTargets`, `setLoupeMagnification`).

- [ ] **Step 3: Implement deletions in `DrawingDragSnap.swift` & changes in `DrawingLoupeGeometry.swift`, `DrawingSession.swift`, `DrawingEditRouter.swift` per D197.2, D198.1, D198.3 & D199.2–3**

  - `DrawingDragSnap.swift` + `DrawingLoupeGeometry.swift`: delete `DrawingDragSnap.verticalGridStepPt` and `DrawingLoupeLayout.verticalGridStepPt(magnification:)` together; add `visualHorizontalGridStepPt`, update `DrawingLoupeState` (`draggingDrawingID: DrawingID?`, `headerTitle`, `trailingBadgeText`), add `magnification` parameter + normalization to `buildState`, implement `buildPreviewState` & 16-candle `previewFallbackCandles` (matching Spec D198.1 geometry).
  - `DrawingSession.swift`: add `LoupePreviewSource` (`Equatable, Sendable`), `@ObservationIgnored private var previewSources: [Int: LoupePreviewSource] = [:]`, `snapTargets`, `loupeMagnification`, `init` defaults, `seedGlobalDefaults` update, internal mutators, and clear `previewSources.removeAll()` in `deactivate()` and `restoreDrawingSessionAfterPeriodChange()` (preventing stale viewport leakage). Ensure zero `public func` mutators.
  - `DrawingEditRouter.swift`: rename `snapToggleEnabled` → `drawingSettingsEnabled`, add `setSnapTargets` and `setLoupeMagnification` each containing literal `nodeDragInFlight(`.

- [ ] **Step 4: Run tests to verify pass**

Run: `cd ios/Contracts && swift test --filter "DrawingLoupeGeometryTests|DrawingSessionSourceGuardTests|NodeDragSourceGuardTests"`
Expected: PASS (0 failures).

- [ ] **Step 5: Commit Task 2**

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingDragSnap.swift \
  ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingLoupeGeometry.swift \
  ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingSession.swift \
  ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingEditRouter.swift \
  ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingLoupeGeometryTests.swift \
  ios/Contracts/Tests/KlineTrainerContractsTests/ChartEngine/NodeDragSourceGuardTests.swift
git commit -m "feat(drawing): add dynamic loupe preview state and session/router settings APIs"
```

---

### Task 3: Global Defaults Extension, Tolerant JSON Codec & Session Isolation Tests

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Models/DrawingGlobalDefaults.swift`
- Test: `ios/Contracts/Tests/KlineTrainerContractsTests/Settings/DrawingGlobalDefaultsTests.swift`
- Test: `ios/Contracts/Tests/KlineTrainerPersistenceTests/DefaultSettingsDAOTests.swift`
- Test: `ios/Contracts/Tests/KlineTrainerPersistenceTests/DrawingSessionGlobalDefaultsTests.swift`

**Interfaces:**
- Consumes: `DrawingSnapTargets`, `DrawingDragSnap.defaultLoupeMagnification`, `DrawingDragSnap.normalizedLoupeMagnification` (Task 1); `DrawingSession.seedGlobalDefaults` & `setSnapTargets` / `setLoupeMagnification` (Task 2).
- Produces in `DrawingGlobalDefaults.swift`:
  - `public var snapTargets: DrawingSnapTargets`
  - `public var loupeMagnification: CGFloat`
  - Updated `init`, `normalized()`, `resetAll()`, `settingsRowSummary()`, `encodeJSONString()`, `decodeTolerant(from:)`, private `decodeStrictFiniteDouble(_:)`

- [ ] **Step 1: Add failing tests in `DrawingGlobalDefaultsTests.swift`, `DefaultSettingsDAOTests.swift`, `DrawingSessionGlobalDefaultsTests.swift`**

  - `DrawingGlobalDefaultsTests`:
    - `normalized()` normalizes `loupeMagnification`; `resetAll()` restores `snapEnabled = true`, `snapTargets = .all`, `loupeMagnification = 2.2`; `resetTool(_:)` leaves snap & magnification untouched.
    - `settingsRowSummary()` branches: default → `"吸附开"`; `!snapEnabled` → `"吸附关"`; `snapEnabled && snapTargets.isEmpty` → `"吸附未选"`; partial e.g. `H+C` → `"吸附 HC"`; non-default magnification e.g. `2.8` appends `" · 2.8x"`; custom tool count prefix preserved.
    - JSON roundtrip & backwards compat: old P6 JSON without `"snapTargets"` / `"loupeMagnification"` decodes to `.all` & `2.2`; malformed `"snapTargets"` (non-dict or `0`/`1`/`"true"` keys) falls back per-key `true` or `.all`; malformed `"loupeMagnification"` (`true`, `"2.5"`, `NaN`, out-of-range `9.0` clamped or non-number fallback `2.2`) decoded safely by `decodeStrictFiniteDouble`.
  - `DefaultSettingsDAOTests`: extend custom `DrawingGlobalDefaults` roundtrip, `resetCapital` preservation, and `repairAllToDefaults` clear checks with non-default `snapTargets` & `loupeMagnification`.
  - `DrawingSessionGlobalDefaultsTests`: verify all 5 coordinator entry points inject `snapEnabled` + `snapTargets` + `loupeMagnification`; verify mutating snap/targets/magnification via `DrawingEditRouter` leaves `settingsStore.settings.drawingGlobalDefaults` unchanged and the next session re-seeds from global settings.

- [ ] **Step 2: Run tests to verify failure**

Run: `cd ios/Contracts && swift test --filter "DrawingGlobalDefaultsTests|DefaultSettingsDAOTests|DrawingSessionGlobalDefaultsTests"`
Expected: FAIL (missing `snapTargets` / `loupeMagnification` fields).

- [ ] **Step 3: Implement `DrawingGlobalDefaults.swift` per D199.1**

Extend struct properties, `init`, `normalized()`, `resetAll()`, `settingsRowSummary()`, `encodeJSONString()`, and `decodeTolerant(from:)` using `decodeStrictBool` and `decodeStrictFiniteDouble` (excluding `CFBoolean` / strings / non-finite numbers), preserving G5 & G7 source guard rules.

- [ ] **Step 4: Run tests to verify pass**

Run: `cd ios/Contracts && swift test --filter "DrawingGlobalDefaultsTests|DefaultSettingsDAOTests|DrawingSessionGlobalDefaultsTests"`
Expected: PASS (0 failures).

- [ ] **Step 5: Commit Task 3**

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/Models/DrawingGlobalDefaults.swift \
  ios/Contracts/Tests/KlineTrainerContractsTests/Settings/DrawingGlobalDefaultsTests.swift \
  ios/Contracts/Tests/KlineTrainerPersistenceTests/DefaultSettingsDAOTests.swift \
  ios/Contracts/Tests/KlineTrainerPersistenceTests/DrawingSessionGlobalDefaultsTests.swift
git commit -m "feat(settings): persist OHLC snapTargets and loupeMagnification in DrawingGlobalDefaults"
```

---

### Task 4: UIKit Loupe Canvas Enhancements, `DrawingLoupePreviewView` & `ChartContainerView` Wiring

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/DrawingLoupeView.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/ChartContainerView.swift`

**Interfaces:**
- Consumes: `DrawingLoupeLayout.visualHorizontalGridStepPt`, `DrawingLoupeState.draggingDrawingID` (`Optional`), `headerTitle`, `trailingBadgeText` (Task 2); `DrawingSession.setPreviewSource`, `snapTargets`, `loupeMagnification` (Task 2); `DrawingNodeDrag.resolvePayload(..., snapTargets:)` (Task 1).
- Produces in `DrawingLoupeView.swift` (`#if canImport(UIKit)`):
  - `public struct DrawingLoupePreviewView: UIViewRepresentable` (wraps `DrawingLoupeCanvasView`, `isUserInteractionEnabled = false`, updates `view.state = state`)

- [ ] **Step 1: Update `DrawingLoupeView.swift` per D198.2**

  - In `drawMagnifiedGrid`: draw symmetric horizontal reference lines spaced by `DrawingLoupeLayout.visualHorizontalGridStepPt` (`24.0pt`) centered around `bounds.midY` using soft grid alpha (dark `0.22`, light `0.28`), keeping vertical candle-center lines aligned.
  - In `drawDrawings`: guard `!state.drawings.isEmpty`.
  - In `drawFocusOverlay`: draw selection node dots only when `let draggingDrawing` is non-nil; always draw the center crosshair (green when `snapMatch != nil`, subtle palette color otherwise).
  - In `drawHeaderPills`: render `state.headerTitle` on leading pill; render green `match.badgeText` on trailing pill when `state.snapMatch != nil`, else render neutral translucent `trailingBadgeText` pill when non-nil (e.g. `"2.2x"`).
  - Add `public struct DrawingLoupePreviewView: UIViewRepresentable` hosting `DrawingLoupeCanvasView` with `isUserInteractionEnabled = false`.

- [ ] **Step 2: Update `ChartContainerView.swift` per D198.3**

  - In `rebuildRenderState`: call `session.setPreviewSource(nil, panel: panel)` in both empty-candles and degenerate-bounds early returns, and call `session.setPreviewSource(DrawingSession.LoupePreviewSource(viewport: newState.viewport, visibleCandles: newState.visibleCandles, displayScale: view.traitCollection.displayScale), panel: panel)` in the valid render branch.
  - In `syncLoupeForResolvedDrag`: pass `magnification: session.loupeMagnification` into `DrawingLoupeLayout.buildState(...)`.
  - In `handleNodeDrag`: pass `snapTargets: session.snapTargets` to all **3** `DrawingNodeDrag.resolvePayload` calls (`.began`, `.changed`, `.ended`/`.cancelled`).

- [ ] **Step 3: Run Host regression smoke check**

Run: `cd ios/Contracts && swift test --filter "NodeDrag|DrawDrawings"`
Expected: PASS (regression smoke only — both `DrawingLoupeView.swift` and `ChartContainerView.swift` are `#if canImport(UIKit)`-gated, so real UIKit compilation & behavioral tests run in Task 7).

- [ ] **Step 4: Commit Task 4**

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/Render/DrawingLoupeView.swift \
  ios/Contracts/Sources/KlineTrainerContracts/Render/ChartContainerView.swift
git commit -m "feat(render): add DrawingLoupePreviewView, soft grid, and previewSource publishing"
```

---

### Task 5: Shared `DrawingSnapLoupeControlsView`, `DrawingSettingsPopover`, Bottom Bar `⚙️`, `TrainingView` Wiring & UI Guards

**Files:**
- Delete: `ios/Contracts/Sources/KlineTrainerContracts/UI/DrawingSnapPopover.swift`
- Create: `ios/Contracts/Sources/KlineTrainerContracts/UI/DrawingSnapLoupeControlsView.swift`
- Create: `ios/Contracts/Sources/KlineTrainerContracts/UI/DrawingSettingsPopover.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/DrawingModeBar.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingView.swift`
- Test: `ios/Contracts/Tests/KlineTrainerContractsTests/Render/DrawingInteractionUISourceGuardTests.swift`

**Interfaces:**
- Consumes: `DrawingSnapTargets`, `DrawingDragSnap.loupeMagnificationRange`/`loupeMagnificationStep`, `DrawingSession.LoupePreviewSource`, `DrawingLoupeLayout.buildPreviewState`, `DrawingLoupePreviewView`, `DrawingEditRouter.drawingSettingsEnabled`/`setSnapEnabled`/`setSnapTargets`/`setLoupeMagnification`.
- Produces in `DrawingSnapLoupeControlsView.swift`:
  ```swift
  struct DrawingSnapLoupeControlsView: View {
      let snapEnabled: Bool
      let snapTargets: DrawingSnapTargets
      let magnification: CGFloat
      let previewSource: DrawingSession.LoupePreviewSource?
      let effectiveScheme: AppColorScheme
      let isEditingEnabled: Bool
      let onSetSnapEnabled: (Bool) -> Void
      let onSetSnapTargets: (DrawingSnapTargets) -> Void
      let onSetMagnification: (CGFloat) -> Void
  }
  ```
- Produces in `DrawingModeBar.swift`:
  - `DrawingBottomBar` removes `snapToggleEnabled` & `onLongPressLock`; adds trailing defaults `let settingsEnabled: Bool = true`, `let onToggleSettings: () -> Void = {}` (preserving existing `DrawingBottomBarHeightTests` call site).

- [ ] **Step 1: Update `DrawingInteractionUISourceGuardTests.swift` first (Red)**

  - Update `bottomBarHasExactlyFiveKeys` (rename or keep method, update assertions): expect `6` `Button`s, `.disabled(!lockEnabled)` on 🔒, absence of `onLongPressLock` / `snapToggleEnabled` / `suppressNextLockTap`, presence of `gearshape`, `"画线设置"`, and `.disabled(!settingsEnabled)`.
  - Update `trainingViewWiresSnapToRouter`: expect `DrawingEditRouter.drawingSettingsEnabled(engine: engine)`, `DrawingEditRouter.setSnapEnabled(`, `DrawingEditRouter.setSnapTargets(`, `DrawingEditRouter.setLoupeMagnification(`, `DrawingSettingsPopover(`, and `DrawingLoupeHostView(`; assert `DrawingSnapPopover` is no longer referenced.

- [ ] **Step 2: Run UI & shell source guard tests to verify failure**

Run: `cd ios/Contracts && swift test --filter DrawingInteractionUISourceGuardTests`
Expected: FAIL.

- [ ] **Step 3: Delete `DrawingSnapPopover.swift`, create `DrawingSnapLoupeControlsView.swift` & `DrawingSettingsPopover.swift`, modify `DrawingModeBar.swift` & `TrainingView.swift` per D200**

  - Remove `DrawingSnapPopover.swift`.
  - `DrawingSnapLoupeControlsView.swift`: master `"价格吸附"` green `Toggle` (`#34C759`), 4-column equal-width OHLC capsule toggles (`"最高 H"`, `"最低 L"`, `"开盘 O"`, `"收盘 C"`), Decision 3A disabled/dimmed state (`opacity(0.42)`, `.disabled(true)`) when `!snapEnabled` and hint `"未勾选任何价位，当前不会触发吸附"` when `snapEnabled && snapTargets.isEmpty`, `"放大镜倍率"` slider (`1.5...3.5`, `step: 0.1`, monospaced `"%.1fx"` + `1.5x`/`2.2x`/`3.5x` ticks), `114pt` `#if canImport(UIKit)` `DrawingLoupePreviewView` fed by `DrawingLoupeLayout.buildPreviewState`.
  - `DrawingSettingsPopover.swift` (`#if canImport(UIKit)`-gated, mirroring deleted `DrawingSnapPopover.swift` because it references UIKit-gated `BottomBarMetrics.height`): full-screen `Color.black.opacity(0.001)` tap scrim (`onDismiss`), floating `.bottomTrailing` material card (`maxWidth: 336`, `.padding(.trailing, 12)`, `.padding(.bottom, BottomBarMetrics.height + 8)`), header `"画线设置"` + `"仅本局生效"` pill, embedding `DrawingSnapLoupeControlsView`.
  - `DrawingModeBar.swift`: strip lock long-press & `suppressNextLockTap`, restore pure `.disabled(!lockEnabled)`, use `HStack(spacing: 6)` + `.padding(.horizontal, 12)`, append trailing `⚙️` (`gearshape`) after `Spacer(minLength: 4)` with `.accessibilityLabel("画线设置").disabled(!settingsEnabled)`. Keep trailing defaults `settingsEnabled: Bool = true, onToggleSettings: @escaping () -> Void = {}` on `DrawingBottomBar`.
  - `TrainingView.swift`: replace `@State private var snapMenuPresented = false` with `drawingSettingsPresented`; wire `settingsEnabled: DrawingEditRouter.drawingSettingsEnabled(engine: engine)` and `onToggleSettings` (commits/cancels text edit first then toggles `drawingSettingsPresented`); dismiss popover in other bottom bar button actions (`类型` / `🔒` / `🗑` / `↩` / `↪`); swap `DrawingSnapPopover` overlay for `DrawingSettingsPopover` **and change `.overlay(alignment: .bottomLeading)` (`TrainingView.swift:477`) to `.overlay(alignment: .bottomTrailing)`**; **in-place** update the 5 existing `.onChange` assignments (`upperPanel.period`, `lowerPanel.period`, `drawingModeActive` strictly `if`-free, `globalTickIndex`, `nodeDragOwner != nil`) and add 1 line `drawingSettingsPresented = false` inside existing `isPolylineDraftActive` handler (zero duplicate `.onChange`).

- [ ] **Step 4: Run all UI & shell source guard tests + bottom bar height tests**

Run: `cd ios/Contracts && swift test --filter "DrawingInteractionUISourceGuardTests|DrawingStylePanelSourceGuardTests|TrainingViewShellSourceGuardTests|DrawingBottomBarHeightTests"`
Expected: PASS (0 failures).

- [ ] **Step 5: Commit Task 5**

```bash
git rm ios/Contracts/Sources/KlineTrainerContracts/UI/DrawingSnapPopover.swift
git add ios/Contracts/Sources/KlineTrainerContracts/UI/DrawingSnapLoupeControlsView.swift \
  ios/Contracts/Sources/KlineTrainerContracts/UI/DrawingSettingsPopover.swift \
  ios/Contracts/Sources/KlineTrainerContracts/UI/DrawingModeBar.swift \
  ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingView.swift \
  ios/Contracts/Tests/KlineTrainerContractsTests/Render/DrawingInteractionUISourceGuardTests.swift
git commit -m "feat(ui): simplify lock button, add bottom bar settings key and in-game popover"
```

---

### Task 6: Home `SettingsDrawingDefaultsView` Card, Docked Bar Simplification & Source Guards

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsDrawingDefaultsView.swift`
- Test: `ios/Contracts/Tests/KlineTrainerContractsTests/UI/SettingsDrawingDefaultsSourceGuardTests.swift`

**Interfaces:**
- Consumes: `DrawingSnapLoupeControlsView` (Task 5), `DrawingGlobalDefaults.snapTargets` & `loupeMagnification` (Task 3).

- [ ] **Step 1: Update `SettingsDrawingDefaultsSourceGuardTests.swift` first (Red)**

  - Update `settingsDrawingDefaultsViewGuards`: expect `"恢复全部画线默认（含吸附与倍率）"` and `code.contains("DrawingSnapLoupeControlsView(")` alongside retained `"吸附"`, `HomeSurfaceTheme.lossColor`, `applyDraftChange` / `draftDefaults`, and forbidden-types isolation checks.
  - Update `modelAndSessionGuards`: check `snapTargets` & `loupeMagnification` properties plus non-`public` `setSnapTargets` & `setLoupeMagnification` mutators on `DrawingSession`.

- [ ] **Step 2: Run Settings source guard tests to verify failure**

Run: `cd ios/Contracts && swift test --filter SettingsDrawingDefaultsSourceGuardTests`
Expected: FAIL.

- [ ] **Step 3: Implement `SettingsDrawingDefaultsView.swift` per D201**

  - Add `snapAndLoupeCard` inside `ScrollView` below `parametersCard` with `HomeSurfaceTheme.cardBackground`, `RoundedRectangle(cornerRadius: 16, style: .continuous)`, hairline border, header retaining `SettingsRowBadge(systemName: "magnet", color: HomeSurfaceTheme.lossColor(for: colorScheme))` + `"吸附与放大镜"`, and `DrawingSnapLoupeControlsView` (`previewSource: nil`, `isEditingEnabled: true`; toggles use `applyDraftChange(..., debounced: false)`, slider uses `applyDraftChange(..., debounced: true)`).
  - Simplify `dockedBottomBar` to `Divider() + toolSelectorGrid` (removing the old docked snap card).
  - Update reset confirmation text to `"恢复全部画线默认（含吸附与倍率）"`.
  - Make zero references to `KLineView`, `TrainingEngine`, or `RenderStateBuilder`.

- [ ] **Step 4: Run Settings source guard tests to verify pass**

Run: `cd ios/Contracts && swift test --filter "SettingsDrawingDefaultsSourceGuardTests|SettingsServerViewSourceGuardTests"`
Expected: PASS (0 failures).

- [ ] **Step 5: Commit Task 6**

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsDrawingDefaultsView.swift \
  ios/Contracts/Tests/KlineTrainerContractsTests/UI/SettingsDrawingDefaultsSourceGuardTests.swift
git commit -m "feat(settings-ui): add snap and loupe preview card to Home Drawing Defaults view"
```

---

### Task 7: Catalyst UIKit Integration Tests, 390pt Fit Test, Baseline Sync & Full 4-Gate Verification

**Files:**
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Render/DrawingLoupeIntegrationTests.swift`
- Modify: `.github/scripts/catalyst-uikit-baseline.txt`
- Modify: `.github/scripts/catalyst-total-baseline.txt`
- Modify: `.github/scripts/fixtures/pass-main-current.log`
- Modify: `.github/scripts/fixtures/all-passed.tests.json`
- Modify: `.github/scripts/catalyst-gate.test.sh`
- Modify: `docs/superpowers/acceptance/2026-09-01-finalize-alert-truthful-exit.md`

**Interfaces:**
- Consumes: all P4.1 changes from Tasks 1–6.

- [ ] **Step 1: Update & expand `DrawingLoupeIntegrationTests.swift` (`#if canImport(UIKit)`)**

  - Update any fixed-translation assertions sensitive to switching from `5pt` quantization to `1.5pt` deadzone + continuous follow.
  - Add Catalyst UIKit `@Test("...")` cases:
    1. Loupe magnification seeded at `2.8x` propagates into `session.activeLoupeState?.magnification == 2.8`.
    2. `snapTargets = DrawingSnapTargets(high: false, low: false, open: false, close: true)` snaps exclusively to candle `close` with `"吸附 C %.2f"` badge; `snapTargets = .none` or `snapEnabled = false` produces `snapMatch == nil`.
    3. `ChartContainerView.rebuildRenderState` publishes non-nil `previewSource` and `DrawingLoupePreviewView` / `DrawingLoupeCanvasView` renders non-empty pixels for `buildPreviewState`.
    4. **390pt bottom bar width-fit test:** host `DrawingBottomBar` (6 keys) inside `UIHostingController` constrained to `width: 390`, layout pass verifies `fittingSize.width <= 390.0` and zero clipping/compression.

- [ ] **Step 2: Run Host full suite (`swift test`)**

Run: `cd ios/Contracts && swift test`
Expected: PASS (0 failures, including Persistence tests).

- [ ] **Step 3: Run Mac Catalyst test suite and sync baselines/fixtures/gate self-tests**

  1. Run Catalyst test build capturing log & xcresult:
     `cd ios/Contracts && xcodebuild test -scheme KlineTrainerContracts-Package -destination 'platform=macOS,variant=Mac Catalyst' -only-testing:KlineTrainerContractsTests -derivedDataPath /tmp/derived -resultBundlePath /tmp/catalyst.xcresult 2>&1 | tee /tmp/catalyst-build.log`
  2. Regenerate `.github/scripts/catalyst-uikit-baseline.txt`:
     `python3 .github/scripts/uikit-expected-tests.py > .github/scripts/catalyst-uikit-baseline.txt`
  3. Update `.github/scripts/catalyst-total-baseline.txt` if actual Catalyst test count drifts outside `±30`, and re-trim `.github/scripts/fixtures/pass-main-current.log` + `.github/scripts/fixtures/all-passed.tests.json` from the genuine `/tmp/catalyst-build.log` + `/tmp/catalyst.xcresult` following the exact repo pattern in `.github/scripts/catalyst-gate.test.sh` (plus update `catalyst-gate.test.sh` & `docs/superpowers/acceptance/2026-09-01-finalize-alert-truthful-exit.md` summary count if needed).
  4. Verify both Catalyst gates pass:
     `bash .github/scripts/catalyst-gate.sh /tmp/catalyst-build.log && bash .github/scripts/catalyst-gate.test.sh`
  Expected: `GATE PASS` and all gate self-tests pass (exit 0).

- [ ] **Step 4: Run iOS Simulator App build & incremental Swift lint check**

  - `xcodebuild build -project ios/KlineTrainer/KlineTrainer.xcodeproj -scheme KlineTrainer -destination 'generic/platform=iOS Simulator' -derivedDataPath /tmp/app-derived CODE_SIGNING_ALLOWED=NO`
  - `./scripts/quality-check.sh --swift --incremental --base origin/main --enforce-mode lint`
  Expected: both exit 0 (`** BUILD SUCCEEDED **` and zero lint violations).

- [ ] **Step 5: Verify isolation boundary & commit Task 7**

Verify `git diff --name-only origin/main...HEAD` touches ZERO files in the §2 ban list and ZERO `CONTRACT_VERSION` / SQLite migration files, then commit Task 7:
```bash
git add ios/Contracts/Tests/KlineTrainerContractsTests/Render/DrawingLoupeIntegrationTests.swift \
  .github/scripts/catalyst-uikit-baseline.txt \
  .github/scripts/catalyst-total-baseline.txt \
  .github/scripts/fixtures/pass-main-current.log \
  .github/scripts/fixtures/all-passed.tests.json \
  .github/scripts/catalyst-gate.test.sh \
  docs/superpowers/acceptance/2026-09-01-finalize-alert-truthful-exit.md
git commit -m "test(catalyst): add P4.1 UIKit integration tests and sync Catalyst baselines"
```

---

## Independent Plan Review Log (L2 Plan Review)

| Round | Reviewer | Model / Tier | Mode | Verdict | Summary |
|---|---|---|---|---|---|
| 1 | `go_glm53` (`omp_review`) | `opencode-go/glm-5.3` / `high` | `repository_read_only` (`read,grep,glob`) | `CHANGES_REQUIRED` | 指出 1 Major（`M1`：`DrawingLoupeGeometry.swift:62-65` 仍引用 `DrawingDragSnap.verticalGridStepPt`，需将 `verticalGridStepPt` 删除推迟到 Task 2 一并清除以保 Task 1 Host 绿灯）、3 Minor（`m1` 明确 Tasks 2–4 中间 commit 不编 Catalyst/iOS；`m2` `DrawingSettingsPopover.swift` 须加 `#if canImport(UIKit)` 门控；`m3` `TrainingView.swift:477` `.bottomLeading` 须改 `.bottomTrailing`）与 3 Suggestions（`s1`~`s3`）。已在修订版关闭，待 Round 2 复审。 |
| 2 | `go_glm53` (`omp_review`) | `opencode-go/glm-5.3` / `high` | `repository_read_only` (`read,grep,glob`) | `PASS` | `M1`/`m1`/`m2`/`m3`/`s2`/`s3` 全部核验闭合；0 Critical / 0 Major / 0 Minor 残留。 |

```text
Review: P4.1 Implementation Plan (docs/superpowers/plans/2026-12-05-drawing-tools-P4-1-snap-loupe-settings.md)
Tier: L2
Reviewer requested: omp_review / opencode-go / glm-5.3 / high (repository_read_only: read,grep,glob)
Runtime observed: provider=opencode-go, model=glm-5.3, stopReason=stop, errors=none, tools={R1:{read:20,grep:32,glob:3}, R2:{read:11,grep:5,glob:1}} (server-side billing/effort telemetry not independently observable)
Reason: W3 Plan 阶段独立 L2 评审（TDD 任务拆分、Host/UIKit 编译分离、源码守卫集合等式与清理锚点核验）
Outcome: PASS
Rounds: 2 / 3 / 6
Failed invocations: 0 (standard sandbox blocked omp as expected; retried cleanly via BypassSandbox)
Fallback / escalation: none
Budget extensions: none
Unresolved blockers: none
```
