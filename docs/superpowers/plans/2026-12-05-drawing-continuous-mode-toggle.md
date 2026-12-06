# Drawing Continuous Mode Toggle (A1.5) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans (selected per `workflow-routing` §4 because Tasks 1–4 share tightly coupled contracts across `KlineTrainerContracts` and `DrawingGlobalDefaults` / `DrawingSession` / `DrawingEditRouter` / SwiftUI views). Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add the `continuousDrawingEnabled: Bool` toggle (default `true`) both to Home global drawing defaults (`SettingsDrawingDefaultsView` / `DrawingGlobalDefaults`) and to the in-game `⚙` settings popover (`DrawingSettingsPopover` via shared `DrawingSnapLoupeControlsView`), so when disabled (`false`), committing any drawing keeps the newly committed drawing selected and transitions the session to `.select` (next blank tap clears selection without drawing; tapping a tool re-enters `.draw`).

**Architecture:** Extend `DrawingGlobalDefaults` (with tolerant JSON decode defaulting missing keys to `true` and zero DB schema / `CONTRACT_VERSION` changes), `DrawingSession` (seeded via `seedGlobalDefaults`, transitioning `mode = .select` inside `setCommittedSelection(id:panel:)` when `!continuousDrawingEnabled`), and `DrawingEditRouter.setContinuousDrawingEnabled(_:engine:)` (guarded by `!nodeDragInFlight(engine:)`). Share one `"连续画线"` toggle in `DrawingSnapLoupeControlsView` across both Home Settings and the in-game `DrawingSettingsPopover` without any in-game write-back to `SettingsStore`.

**Tech Stack:** Swift 6 / SwiftPM (`ios/Contracts`), SwiftUI + UIKit (`#if canImport(UIKit)`), Swift Testing + XCTest, GRDB SQLite (`SettingsDAOImpl`), Mac Catalyst & iOS Simulator `xcodebuild`.

**Spec:** Confirmed user requirements & 3 approved design decisions from the Track A · A1.5 request (Workflow Routing V1.0.0 **W2**; no separate formal spec required per `workflow-routing` §3):
1. When `continuousDrawingEnabled == false`, committing any of the 11 drawing tools (`commitPendingAndSelect` / `finishPolylineDraft` / `commitOrCancelTextEdit`) keeps the committed drawing selected and switches `DrawingSession.mode` to `.select`; `DrawingTypeOverlay` automatically unlights tool icons (`isLit = isDrawMode && activeTool == t`); style panel edits in `.select` follow D49 (edit only the selected line, never session default); next blank tap clears selection without drawing; tapping any tool re-enters `.draw`.
2. In-game `⚙` toggling of `continuousDrawingEnabled` is a pure configuration update: never mutates `mode`, `selectedDrawingID`, or in-flight `pendingAnchors` (toggling OFF mid-draft lets the draft finish and switches to `.select` upon commit; toggling ON in `.select` keeps selection until a tool is tapped).
3. `DrawingSnapLoupeControlsView` places the `"连续画线"` toggle at the top above a `Divider()`; `SettingsDrawingDefaultsView` renames the second card to `"画线交互与辅助"` and reset-all button to `"恢复全部画线默认（含连续画线、吸附与倍率）"`; `DrawingGlobalDefaults.settingsRowSummary()` stays unchanged when `continuousDrawingEnabled == true` and appends `" · 单次画线"` when `false`.

## Global Constraints

- Zero SQLite schema migration and zero `CONTRACT_VERSION` change.
- Zero `Sources/` compiler warnings (`catalyst-gate.sh` G4).
- Strict parallel isolation ban list (DO NOT MODIFY):
  - `Geometry.swift`, `RenderStateBuilder.swift`, `KLineView+AxisGrid.swift`, `KLineView+Candles.swift`, `KLineView+Volume.swift`, `KLineView+MACD.swift`.
  - `SettingsPanel.swift`, `SettingsRoute.swift`, `SettingsStore.swift`.
  - `backend/**`, `Models.swift`, `CONTRACT_VERSION`, or SQLite migrations.
- `DrawingSession` mutators MUST remain `internal` (never `public func`), verified by `DrawingSessionSourceGuardTests`.
- `DrawingSession.setMode(` MUST keep its single call site in `DrawingEditRouter.selectOrToggleTool` (`DrawingInteractionUISourceGuardTests`); therefore `setCommittedSelection(id:panel:)` assigns `mode = .select` directly instead of calling `setMode`.
- `DrawingEditRouter.setContinuousDrawingEnabled(_:engine:)` MUST guard `!nodeDragInFlight(engine:)` and be added to `NodeDragSourceGuardTests` G14 (`engineWriteAPILiterals`, `writes`, `enabled`).
- Verification gates: Host `swift test --package-path ios/Contracts` (both Swift Testing AND XCTest 0 failures), Mac Catalyst `xcodebuild test` + `bash .github/scripts/catalyst-gate.sh` + `bash .github/scripts/catalyst-gate.test.sh` (with baseline/fixture sync if UIKit tests are added), iOS Simulator app build, and `./scripts/quality-check.sh --swift`.

## Review Focus

1. **Legacy & malformed JSON backward compatibility:** Legacy `app_settings` JSON without `"continuousDrawingEnabled"`, or corrupted non-Bool values (`0`, `1`, `"false"`, `null`), must decode cleanly to `continuousDrawingEnabled == true` without rejecting the whole `DrawingGlobalDefaults` payload.
2. **Text annotation tap-blank commit vs. deselect:** In `.text` mode with `continuousDrawingEnabled == false`, tapping blank chart while editing (`isTextEditingActive`) commits the text bubble, selects it, and switches to `.select` on that same tap (returning immediately before `.select` tap handling) so the bubble stays selected until the *next* blank tap. Empty/whitespace text cancel does not commit and keeps `.draw`.
3. **Review mode safety:** Review mode has no tool bar or `.select` mode (`routeAndSelect` returns at step ⑤ before `setCommittedSelection` when `engine.flow.mode == .review`). Even with `continuousDrawingEnabled == false` seeded from global defaults, Review commits stay in `.draw` with `selectedDrawingID == nil` so Review floating pencil drawing never gets stuck.
4. **Mid-draft & in-session isolation:** Toggling `continuousDrawingEnabled` via `DrawingEditRouter.setContinuousDrawingEnabled` mid-draft preserves `pendingAnchors`, `isPolylineDraftActive`, and `activeTextEdit`, is blocked while `nodeDragInFlight` is true, and never writes back to `SettingsStore` / DB across sessions (including Normal, Replay, Review, ResumePending, ResumePendingReplay, ResumePendingReview).
5. **Post-commit `.select` consistency & undo safety:** When `continuousDrawingEnabled == false` commits a line and enters `.select`, `DrawingEditRouter.applyPanelStyleMutation`, `toggleLockSelected`, `deleteSelected`, `nodeDragPreconditions`, and `undo` all operate on the selected line coherently; `undo` clears `selectedDrawingID` via `syncSelectionByState` with zero dangling selection.

---

## File Structure Map

| Action | File | Responsibility |
|---|---|---|
| Modify | `ios/Contracts/Sources/KlineTrainerContracts/Models/DrawingGlobalDefaults.swift` | Add `continuousDrawingEnabled: Bool = true`, `normalized()`, `resetAll()`, `settingsRowSummary()`, JSON encode/tolerant decode |
| Modify | `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingSession.swift` | Add `continuousDrawingEnabled: Bool = true`, `init`, `setContinuousDrawingEnabled(_:)`, `seedGlobalDefaults`, and conditional `mode = .select` in `setCommittedSelection(id:panel:)` |
| Modify | `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingEditRouter.swift` | Add `setContinuousDrawingEnabled(_:engine:)` with `!nodeDragInFlight(engine:)` + `drawingModeActive` gate |
| Modify | `ios/Contracts/Sources/KlineTrainerContracts/UI/DrawingSnapLoupeControlsView.swift` | Add top `"连续画线"` Toggle + `Divider()` bound to `continuousDrawingEnabled` / `onSetContinuousDrawingEnabled` |
| Modify | `ios/Contracts/Sources/KlineTrainerContracts/UI/DrawingSettingsPopover.swift` | Forward `continuousDrawingEnabled` / `onSetContinuousDrawingEnabled` to `DrawingSnapLoupeControlsView` |
| Modify | `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsDrawingDefaultsView.swift` | Rename card 2 to `"画线交互与辅助"`, update reset-all button copy, pass `continuousDrawingEnabled` binding |
| Modify | `ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingView.swift` | Wire `DrawingSettingsPopover` to `engine.drawingSession.continuousDrawingEnabled` & `DrawingEditRouter.setContinuousDrawingEnabled` |
| Modify | 10 Test files + Catalyst baseline/fixtures | Unit tests, persistence roundtrip, source guards (G14/Session/UI/Settings), UIKit integration tests, and Catalyst baseline sync |

---

### Task 1: `DrawingGlobalDefaults.continuousDrawingEnabled` Model, Summary & Tolerant Codec

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Models/DrawingGlobalDefaults.swift`
- Test: `ios/Contracts/Tests/KlineTrainerContractsTests/Settings/DrawingGlobalDefaultsTests.swift`
- Test: `ios/Contracts/Tests/KlineTrainerPersistenceTests/DefaultSettingsDAOTests.swift`

**Interfaces:**
- Produces in `DrawingGlobalDefaults`:
  - `public var continuousDrawingEnabled: Bool`
  - `public init(snapEnabled: Bool = true, snapTargets: DrawingSnapTargets = .all, loupeMagnification: CGFloat = DrawingDragSnap.defaultLoupeMagnification, continuousDrawingEnabled: Bool = true, geometricStyles: [DrawingToolType: DrawingDefaultStyle] = [:], textStyle: DrawingTextDefaultStyle = DrawingTextDefaultStyle())`

- [ ] **Step 1: Write failing tests in `DrawingGlobalDefaultsTests.swift` and `DefaultSettingsDAOTests.swift`**

In `DrawingGlobalDefaultsTests.swift`:
- Assert `DrawingGlobalDefaults.default.continuousDrawingEnabled == true`.
- In `resetAndSummaryState`: verify `resetTool(.golden)` / `resetTool(.text)` preserve `continuousDrawingEnabled == false`; `resetAll()` restores `continuousDrawingEnabled == true`; verify `settingsRowSummary()` appends `" · 单次画线"` when `continuousDrawingEnabled == false` (covering standalone `"吸附开 · 单次画线"`, `"吸附关 · 单次画线"`, `"已自定义 1 项 · 吸附 HC · 2.8x · 单次画线"`), while `continuousDrawingEnabled == true` leaves existing summaries unchanged.
- In `jsonRoundtripAndTolerantDecoding`: set `custom.continuousDrawingEnabled = false` and assert `decodeTolerant(from: encoded) == custom`; assert legacy JSON missing `"continuousDrawingEnabled"` defaults to `true`; assert non-Bool values (`0`, `1`, `"false"`, `null`) strictly fall back to `true`.
In `DefaultSettingsDAOTests.swift`:
- Verify persisting and reloading `AppSettings` with `drawingGlobalDefaults.continuousDrawingEnabled = false` roundtrips cleanly through SQLite `SettingsDAOImpl`.

- [ ] **Step 2: Run tests to verify failure**

Run: `swift test --package-path ios/Contracts --filter "DrawingGlobalDefaultsTests|DefaultSettingsDAOTests"`
Expected: FAIL (missing `continuousDrawingEnabled` property/parameter).

- [ ] **Step 3: Implement `DrawingGlobalDefaults.continuousDrawingEnabled` in `DrawingGlobalDefaults.swift`**

- Add `public var continuousDrawingEnabled: Bool` and `continuousDrawingEnabled: Bool = true` parameter in `init`.
- Preserve `continuousDrawingEnabled` in `normalized()`.
- Keep `resetTool(_:)` untouched; `resetAll()` already assigns `self = .default` (`true`).
- Update `settingsRowSummary()` to append `continuousDrawingEnabled ? "" : " · 单次画线"` at the end of both return branches.
- Add `"continuousDrawingEnabled": normalizedSelf.continuousDrawingEnabled` to `encodeJSONString()` payload.
- Decode `let continuousDrawingEnabled = decodeStrictBool(root["continuousDrawingEnabled"]) ?? true` in `decodeTolerant(from:)` and pass it into `DrawingGlobalDefaults(...)`.

- [ ] **Step 4: Run tests to verify pass and commit**

Run: `swift test --package-path ios/Contracts --filter "DrawingGlobalDefaultsTests|DefaultSettingsDAOTests"`
Expected: PASS (0 failures).
Commit: `feat(settings): add continuousDrawingEnabled to DrawingGlobalDefaults`

---

### Task 2: `DrawingSession` & `DrawingEditRouter` Single-Shot Transition & Session Isolation

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingSession.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingEditRouter.swift`
- Test:
  - `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingCommitRouteTests.swift`
  - `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/PolylineDraftRouterTests.swift`
  - `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/TextInputFlowTests.swift`
  - `ios/Contracts/Tests/KlineTrainerPersistenceTests/DrawingSessionGlobalDefaultsTests.swift`

**Interfaces:**
- Consumes: `DrawingGlobalDefaults.continuousDrawingEnabled`
- Produces in `DrawingSession`:
  - `public private(set) var continuousDrawingEnabled: Bool = true`
  - `public init(snapEnabled: Bool = true, snapTargets: DrawingSnapTargets = .all, loupeMagnification: CGFloat = DrawingDragSnap.defaultLoupeMagnification, continuousDrawingEnabled: Bool = true)`
  - `func setContinuousDrawingEnabled(_ enabled: Bool)` (internal)
- Produces in `DrawingEditRouter`:
  - `@discardableResult static func setContinuousDrawingEnabled(_ enabled: Bool, engine: TrainingEngine) -> Bool`

- [ ] **Step 1: Write failing tests across `DrawingCommitRouteTests`, `PolylineDraftRouterTests`, `TextInputFlowTests`, and `DrawingSessionGlobalDefaultsTests`**

- `DrawingCommitRouteTests.swift`:
  - Single-shot (`continuousDrawingEnabled == false`) commit for `.horizontal` and multi-anchor `.trend`: selects committed line, transitions `mode == .select`, keeps `drawingModeActive == true` and `activeDrawingTool` intact.
  - Post-commit `.select` coherence: `applyPanelStyleMutation` edits committed line only without overwriting `session.defaultStyle`; `lockButtonEnabled`, `deleteButtonEnabled`, `nodeDragPreconditions` are `true`; blank tap (`handleSelectTap`) clears selection (`selectedDrawingID == nil`, `drawings.count` unchanged); second blank tap is no-op; `selectOrToggleTool(tool, engine: engine)` re-enters `.draw` so next line commits and transitions back to `.select`; `DrawingEditRouter.undo` clears `selectedDrawingID` cleanly.
  - Rejected commit (exit a / exit c) when `continuousDrawingEnabled == false` clears selection and remains in `.draw`.
  - Review mode with `continuousDrawingEnabled == false` commits to `reviewDrawings`, `selectedDrawingID == nil`, and stays in `.draw`.
  - Mid-draft toggle (`true -> false` while `pendingAnchors` non-empty) keeps pending anchors and switches to `.select` upon commit; toggling `false -> true` while `.select` preserves `selectedDrawingID` and resumes continuous drawing after picking a tool.
  - `DrawingEditRouter.setContinuousDrawingEnabled` fails closed (`false`) when `nodeDragInFlight` or `!drawingModeActive`.
- `PolylineDraftRouterTests.swift`:
  - `finishPolylineDraft` with `continuousDrawingEnabled == false` commits polyline, selects it, exits draft bar, and transitions `mode == .select`.
  - `cancelPolylineDraft` with `continuousDrawingEnabled == false` preserves `.draw`.
- `TextInputFlowTests.swift`:
  - `commitOrCancelTextEdit` (`.creating` non-empty, both `keepEditingBarOpen: false` and `true`) with `continuousDrawingEnabled == false` commits text, selects it, and transitions `mode == .select` (keeping quiet `.editing` bar when `keepEditingBarOpen: true`).
  - Empty/whitespace `.creating` cancel with `continuousDrawingEnabled == false` does not commit and stays `.draw`.
- `DrawingSessionGlobalDefaultsTests.swift`:
  - Set `defaults.continuousDrawingEnabled = false` in `makeCustomGlobalDefaults()` and assert `session.continuousDrawingEnabled == custom.continuousDrawingEnabled` in `assertSessionMatchesCustom` (covering Normal, Replay, Review, ResumePending, ResumePendingReplay, ResumePendingReview); verify in-session `DrawingEditRouter.setContinuousDrawingEnabled(true, engine: firstEngine)` does not mutate `SettingsStore` or DB.

- [ ] **Step 2: Run tests to verify failure**

Run: `swift test --package-path ios/Contracts --filter "DrawingCommitRouteTests|PolylineDraftRouterTests|TextInputFlowTests|DrawingSessionGlobalDefaultsTests"`
Expected: FAIL (missing `continuousDrawingEnabled` / `setContinuousDrawingEnabled`).

- [ ] **Step 3: Implement `DrawingSession.swift` and `DrawingEditRouter.swift`**

- In `DrawingSession.swift`:
  - Add `public private(set) var continuousDrawingEnabled: Bool = true` and `continuousDrawingEnabled: Bool = true` in `public init(...)`.
  - Add `func setContinuousDrawingEnabled(_ enabled: Bool) { continuousDrawingEnabled = enabled }` (internal).
  - In `seedGlobalDefaults(_:)`: set `continuousDrawingEnabled = normalized.continuousDrawingEnabled`.
  - In `setCommittedSelection(id:panel:)`: after `assignSelection(id: id, panel: panel)`, if `!continuousDrawingEnabled`, assign `mode = .select`.
- In `DrawingEditRouter.swift`:
  - Add `setContinuousDrawingEnabled(_ enabled: Bool, engine: TrainingEngine) -> Bool` guarded by `!nodeDragInFlight(engine: engine)` and `engine.drawingSession.drawingModeActive`.

- [ ] **Step 4: Run tests to verify pass and commit**

Run: `swift test --package-path ios/Contracts --filter "DrawingCommitRouteTests|PolylineDraftRouterTests|TextInputFlowTests|DrawingSessionGlobalDefaultsTests"`
Expected: PASS (0 failures).
Commit: `feat(drawing): support single-shot post-commit select mode in DrawingSession and router`

---

### Task 3: Shared Controls, Dual-Entry UI, Source Guards & UIKit Integration Tests

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/DrawingSnapLoupeControlsView.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/DrawingSettingsPopover.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsDrawingDefaultsView.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingView.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/ChartEngine/NodeDragSourceGuardTests.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingSessionSourceGuardTests.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/UI/SettingsDrawingDefaultsSourceGuardTests.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Render/DrawingInteractionUISourceGuardTests.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Render/ChartContainerViewAutoSelectTests.swift`

**Interfaces:**
- Consumes: `DrawingGlobalDefaults.continuousDrawingEnabled`, `DrawingSession.continuousDrawingEnabled`, `DrawingEditRouter.setContinuousDrawingEnabled(_:engine:)`
- Produces in `DrawingSnapLoupeControlsView` & `DrawingSettingsPopover`:
  - Parameters `continuousDrawingEnabled: Bool` and `onSetContinuousDrawingEnabled: (Bool) -> Void`.

- [ ] **Step 1: Update shared UI & dual entries**

- `DrawingSnapLoupeControlsView.swift`: add `let continuousDrawingEnabled: Bool` and `let onSetContinuousDrawingEnabled: (Bool) -> Void`; place the `"连续画线"` `Toggle` row (`.tint(Self.snapGreen)`, `.accessibilityLabel("连续画线")`, `.disabled(!isEditingEnabled)`) + `Divider()` at the top of `body` `VStack`.
- `DrawingSettingsPopover.swift`: accept `continuousDrawingEnabled` & `onSetContinuousDrawingEnabled` and pass to `DrawingSnapLoupeControlsView`.
- `SettingsDrawingDefaultsView.swift`: rename card 2 title to `"画线交互与辅助"`, update reset-all button copy to `"恢复全部画线默认（含连续画线、吸附与倍率）"`, and wire `continuousDrawingEnabled` / `onSetContinuousDrawingEnabled: { v in applyDraftChange({ $0.continuousDrawingEnabled = v }, debounced: false) }`.
- `TrainingView.swift`: pass `continuousDrawingEnabled: engine.drawingSession.continuousDrawingEnabled` and `onSetContinuousDrawingEnabled: { DrawingEditRouter.setContinuousDrawingEnabled($0, engine: engine) }` to `DrawingSettingsPopover`.

- [ ] **Step 2: Update source guards and add UIKit integration tests**

- `NodeDragSourceGuardTests.swift`: add `"session.setContinuousDrawingEnabled("` to `engineWriteAPILiterals`, add `"setContinuousDrawingEnabled"` to `writes` (14) and `enabled` (8), update test title count.
- `DrawingSessionSourceGuardTests.swift`: add `"func setContinuousDrawingEnabled("` to `drawingSessionMutatorsAreNotPublic`.
- `SettingsDrawingDefaultsSourceGuardTests.swift`: update `"吸附与放大镜"` → `"画线交互与辅助"` and `"恢复全部画线默认（含吸附与倍率）"` → `"恢复全部画线默认（含连续画线、吸附与倍率）"`; add guards for `continuousDrawingEnabled` on `DrawingGlobalDefaults`, `DrawingSession` (internal mutator), and `"连续画线"` in `DrawingSnapLoupeControlsView`.
- `DrawingInteractionUISourceGuardTests.swift`: assert `tv.contains(squeeze("DrawingEditRouter.setContinuousDrawingEnabled("))` in `trainingViewWiresSnapToRouter()`.
- `ChartContainerViewAutoSelectTests.swift` (`#if canImport(UIKit)`):
  - Add test: single-shot horizontal draw (`continuousDrawingEnabled == false`) commits & selects in same frame (`mode == .select`, `renderState.selectedDrawingID == id1`) → 1st blank tap clears selection (`selectedDrawingID == nil`, `renderState.selectedDrawingID == nil`, `drawings.count == 1`) → 2nd blank tap does NOT draw → `DrawingEditRouter.selectOrToggleTool(.horizontal, engine: engine)` re-enters `.draw` and next tap draws `id2`.
  - Add test: single-shot `.text` draw → tap chart commits text (`commitOrCancelTextEdit` path on tap blank), keeps text bubble selected in same frame (`mode == .select`, `selectedDrawingID == textId`, `renderState.selectedDrawingID == textId`) → next blank tap clears selection.

- [ ] **Step 3: Run full Host `swift test` and commit**

Run: `swift test --package-path ios/Contracts`
Verify BOTH Swift Testing summary AND XCTest summary (`Executed N tests, with 0 failures`) pass with 0 failures.
Commit: `feat(ui): wire continuousDrawingEnabled toggle across shared controls and guards`

---

### Task 4: Mac Catalyst, Baseline Sync, iOS App Build & Quality Check

**Files:**
- Modify (baseline/fixtures as needed): `.github/scripts/catalyst-uikit-baseline.txt`, `.github/scripts/catalyst-total-baseline.txt`, `.github/scripts/fixtures/pass-main-current.log`, `.github/scripts/fixtures/all-passed.tests.json`, `.github/scripts/catalyst-gate.test.sh`

- [ ] **Step 1: Regenerate UIKit baseline and run Mac Catalyst `xcodebuild test` + `catalyst-gate.sh`**

```bash
python3 .github/scripts/uikit-expected-tests.py > .github/scripts/catalyst-uikit-baseline.txt
cd ios/Contracts && rm -rf /tmp/catalyst.xcresult /tmp/catalyst-build.log && set -o pipefail && xcodebuild test -scheme KlineTrainerContracts-Package -destination 'platform=macOS,variant=Mac Catalyst' -only-testing:KlineTrainerContractsTests -derivedDataPath /tmp/derived -resultBundlePath /tmp/catalyst.xcresult 2>&1 | tee /tmp/catalyst-build.log
bash .github/scripts/catalyst-gate.sh /tmp/catalyst-build.log
```
Expected: `** TEST SUCCEEDED **` and `catalyst-gate.sh` exit 0.

- [ ] **Step 2: Run & sync `catalyst-gate.test.sh` fixtures/baselines**

Run `bash .github/scripts/catalyst-gate.test.sh`. If total baseline/fixtures fail due to the new UIKit-gated tests, sync `.github/scripts/catalyst-total-baseline.txt`, `.github/scripts/fixtures/pass-main-current.log`, `.github/scripts/fixtures/all-passed.tests.json`, and any count assertion in `.github/scripts/catalyst-gate.test.sh`, then re-run both `catalyst-gate.sh /tmp/catalyst-build.log` and `catalyst-gate.test.sh` until both exit 0. Commit baseline sync.

- [ ] **Step 3: Run iOS Simulator app build, `./scripts/quality-check.sh --swift`, and final Host `swift test`**

```bash
set -o pipefail && xcodebuild build -project ios/KlineTrainer/KlineTrainer.xcodeproj -scheme KlineTrainer -destination 'generic/platform=iOS Simulator' -derivedDataPath /tmp/app-derived CODE_SIGNING_ALLOWED=NO 2>&1 | tee /tmp/app-build.log
./scripts/quality-check.sh --swift
swift test --package-path ios/Contracts
git diff --name-only origin/main
```
Verify:
- iOS app build succeeds with `** BUILD SUCCEEDED **` and zero `error:`.
- `quality-check.sh --swift` exits 0 with no blocking findings.
- Final Host `swift test` passes both Swift Testing and XCTest with 0 failures.
- `git diff --name-only origin/main` touches ZERO forbidden isolation files.
