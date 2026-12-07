# Drawing P5 — Review Mode Full Integration Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Enable full review-mode drawing capability (§12 & D5–D19): unified 6-operation drawing bottom bar + `⚙` settings, two-layer hit-testing with strict read-only `.original` vs mutable `.review` authorization, persistent single-line hide/unhide (`hiddenOriginalIds`) with depth-1 undo/redo + autosave, UI-only `[全部显示] / [全部隐藏]` `0.30`-alpha ghost overlay (main canvas + loupe), hardened `ReviewNetChange` canonicalization, and §12.4 atomic empty-clear (`clearArchive`).

**Architecture:** Track selected drawing provenance explicitly on `DrawingSession` via `DrawingLayer` (`.original` vs `.review`) instead of mutating `Models.swift`. Keep `engine.drawings` strictly read-only in `.review` mode and route all review edits, deletions, styles, locks, text edits, and single-line hide/unhide deltas through `TrainingEngine` (`reviewDrawings` + `loadedReviewHiddenIds` + `reviewDrawingsRevision`), enforcing D40 Hit ≡ Render via a single `RenderStateBuilder.visibleDrawingsWithLayers` pipeline.

**Tech Stack:** Swift 6, SwiftUI, CoreGraphics (cross-platform host `swift test`), UIKit/AppKit Mac Catalyst & iOS (`xcodebuild`), GRDB SQLite (`ReviewArchiveRepositoryImpl`), Swift Testing (`@Test`) & XCTest source guards.

**Spec:** [docs/superpowers/specs/2026-12-06-drawing-tools-P5-review-integration-design.md](../specs/2026-12-06-drawing-tools-P5-review-integration-design.md) (L2 Spec Review Round 2 `PASS`, Decisions D209–D217)

---

## Global Constraints

- **Zero SQLite migrations**: `review_archive` schema MUST NOT change.
- **Zero `CONTRACT_VERSION` changes**.
- **Zero on-disk JSON key or shape changes**: `ReviewArchiveWrapper` remains `{"drawings":[...],"hiddenIds":[...], ...unknownTopLevel}` + bare-array legacy fallback, preserving `LossyDrawingArray.unknownRaw`, `knownFutureFieldPayloads`, `knownFutureEnumPayloads`, and `unknownTopLevel`.
- **Track B (`B2` Indicators) FORBIDDEN**: NEVER edit `Geometry.swift`, `ChartPanelFrames`, `KLineView+Candles.swift`, `KLineView+Volume.swift`, `KLineView+MACD.swift`, `SettingsStore.swift`, `SettingsPanel*`, or top-bar indicator slots in `TrainingView.swift`.
- **Track C (`C1.5` v3-iOS) FORBIDDEN**: NEVER edit `Models.swift` (`DrawingLayer` MUST NOT be placed in `Models.swift`), `TickEngine.swift`, `TrainingSetPeriodSemantics.swift`, `PartialAggregateCandle.swift`, `AxisGridLayout.swift`, `TradeActionBar.swift`, `CrosshairSidebarContent.swift`, `backend/**`, or `CONTRACT_VERSION`.
- **Rule 1A (User-Confirmed, Sanctioned Mockup Divergence)**: Hidden originals revealed via UI-only 「全部显示」 render via `CGContext` `setAlpha(0.30)` across all 11 tools (propagated identically through `DrawingLoupeState` to `DrawingLoupeView`, zero per-tool edits), and selected `.original` drawings show `#8E8E93` `1.5pt` hollow anchor rings with zero solid draggable handles or floating badges (intentionally superseding HTML mockup's `0.28` dashed lines).
- **Rule 2A (User-Confirmed)**: Single-line Hide / Unhide enters depth-1 `DrawingUndoEntry` and bumps `reviewDrawingsRevision` (triggering autosave); bulk UI-only `[全部显示] / [全部隐藏]` NEVER enters undo stack, NEVER mutates `loadedReviewHiddenIds`, NEVER dirties `ReviewNetChange`, NEVER bumps `reviewDrawingsRevision`, and resets on review entry/resume/exit.
- **Rule 3A (User-Confirmed)**: `commitReview(engine:)` clears the entire archive row atomically via `clearArchive` (clearing both `saved`「已复盘」 and `working`「复盘中」) ONLY when `reviewDrawings.isEmpty && loadedReviewHiddenIds.isEmpty && loadedReviewLossy.unknownRaw.isEmpty && loadedReviewUnknownTopLevel.isEmpty`; `hide-only` and unknown-payload archives proceed via `commitSaved`.
- **Source-Guard Discipline**: Preserve `L12 == 1` (`locked: newLocked` in `TrainingEngine.swift`), `L12b == 16` (`drawings` structural write count), `U-G1..U-G7`, `G1`, `G5` (pre-bounds `@Observable` reads in `ChartContainerView.rebuildRenderState`). Note: XCTest suites report via `Executed N tests, with 0 failures` (not Swift Testing tail summary).

---

## Review Focus

1. **D40 Hit ≡ Render with Overlapping Layers + Live Drag/Text Previews (Task 4 & Task 5)**: Tapping overlapping `.review` and `.original` (including revealed ghost `.original`) drawings on either panel selects `.review` first and shares exact `belongsToPanel` / `revealTick <= tick` / `DrawingToolRegistry.tools` / `applyNodeDragOverride` / `applyTextEditProjection` filtering.
2. **Bulk Long-Press Independence (Task 6)**: Long-pressing Key 6 (`隐藏/显示`) on `DrawingBottomBar` opens `ReviewBulkHideMenu` (`[全部显示]` / `[全部隐藏]`) even when `hideTapEnabled == false` (no selection or `.review` selection), and toggling `revealingHiddenOriginals` never touches `loadedReviewHiddenIds`, undo stack, or `reviewDrawingsRevision`.
3. **Strict Empty-Clear vs `hide-only` & Unknown-Payload Fidelity (Task 2)**: `commitReview` with `reviewDrawings == []` and `hiddenOriginalIds == ["O1"]` (or non-empty `unknownRaw` / `unknownTopLevel`) persists via `commitSaved` (`ReviewMarker.saved`), whereas clearing both `reviewDrawings` and `hiddenOriginalIds` with zero unknown payloads calls `clearArchive`, erasing both 「已复盘」 and 「复盘中」 atomically.
4. **Original Read-Only Enforcement Across All Tools (Task 4, Task 5, Task 6)**: Selecting an `.original` `.text` (`.plain` or boxed/callout) or `.cycle`/`.fib` drawing displays `#8E8E93` `1.5pt` hollow anchor rings, sets `typeEnabled == false`, hides `DrawingStylePanel`, blocks node drag, lock, delete, and inline text editing, and enables Key 6 short-tap `隐藏/显示`.
5. **Single-Line Hide/Delete/Edit Undo + Revision Autosave Trigger (Task 2, Task 3, Task 6)**: Single-line hide, unhide, review deletion, and review style/lock/anchor/text edits all enter depth-1 undo/redo and increment `reviewDrawingsRevision` (triggering `.onChange(of: engine.reviewDrawingsRevision)` autosave), while review lifecycle transitions reset `revealingHiddenOriginals = false`.

---

### Task 1: Layered Selection & Hide/Unhide Undo Models (`DrawingLayer`, `DrawingSession`, `DrawingUndoEntry`)

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingSession.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingUndoEntry.swift`
- Modify (compile-compatibility unwrap for optional `drawingsDelta`): `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingEngine.swift:1867`, `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingUndoStackTests.swift:17,60,72,89,401,651`
- Modify (G12/G13 anchor sync): `ios/Contracts/Tests/KlineTrainerContractsTests/ChartEngine/NodeDragSourceGuardTests.swift:261,264,282`
- Create: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingLayerSelectionAndUndoModelTests.swift`

**Interfaces:**
- Consumes: existing `DrawingID`, `PanelId`, `DrawingObject`, `DrawingDefaultStyleDelta`, `DrawingTextDefaultStyleDelta`.
- Produces:
  - `public enum DrawingLayer: Equatable, Sendable { case original, review }`
  - `DrawingSession.selectedLayer: DrawingLayer?` (`public private(set)`), `DrawingSession.revealingHiddenOriginals: Bool` (`public private(set)` = `false`), `DrawingSession.setRevealingHiddenOriginals(_ value: Bool)` (`internal`), `DrawingSession.resetReviewRevealOverride()` (`internal`)
  - `DrawingSession.setSelection(id: DrawingID, panel: PanelId, layer: DrawingLayer? = nil)` and `setCommittedSelection(id: DrawingID, panel: PanelId, layer: DrawingLayer? = nil)` (non-Optional `id` & `panel` matching D54/D82; `clearSelection()` handles clearing)
  - `DrawingUndoEntry.HiddenIdsDelta(before: [DrawingID], after: [DrawingID])` (`internal`), optional `drawingsDelta: DrawingsDelta?`, `hiddenOriginalIdsDelta: HiddenIdsDelta?`, `init(drawingsDelta: DrawingsDelta? = nil, isUndone: Bool = false, defaultDelta: DrawingDefaultStyleDelta? = nil, textDefaultDelta: DrawingTextDefaultStyleDelta? = nil, hiddenOriginalIdsDelta: HiddenIdsDelta? = nil)`

- [ ] **Step 1: Write the failing tests**

Create `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingLayerSelectionAndUndoModelTests.swift`:

```swift
import Testing
@testable import KlineTrainerContracts

@Suite("D209 & D211: DrawingLayer 选中层与 HiddenIdsDelta 模型")
@MainActor
struct DrawingLayerSelectionAndUndoModelTests {
    @Test("D209: setSelection/setCommittedSelection/clearSelection 原子维护 selectedLayer")
    func selectionLayerLifecycle() {
        let s = DrawingSession()
        #expect(s.selectedLayer == nil)
        s.activate(tool: .horizontal)
        s.setMode(.select)
        s.setSelection(id: "orig-1", panel: .upper, layer: .original)
        #expect(s.selectedDrawingID == "orig-1")
        #expect(s.selectedPanel == .upper)
        #expect(s.selectedLayer == .original)

        s.setMode(.draw)
        s.setCommittedSelection(id: "rev-1", panel: .lower, layer: .review)
        #expect(s.selectedDrawingID == "rev-1")
        #expect(s.selectedPanel == .lower)
        #expect(s.selectedLayer == .review)

        s.clearSelection()
        #expect(s.selectedDrawingID == nil)
        #expect(s.selectedPanel == nil)
        #expect(s.selectedLayer == nil)
    }

    @Test("D209: revealingHiddenOriginals 默认 false，resetReviewRevealOverride 重置")
    func revealOverrideReset() {
        let s = DrawingSession()
        #expect(s.revealingHiddenOriginals == false)
        s.setRevealingHiddenOriginals(true)
        #expect(s.revealingHiddenOriginals == true)
        s.resetReviewRevealOverride()
        #expect(s.revealingHiddenOriginals == false)
    }

    @Test("D211: DrawingUndoEntry 支持仅 hiddenOriginalIdsDelta 且保留既有参数顺序与默认值")
    func hiddenIdsUndoEntry() {
        let delta = DrawingUndoEntry.HiddenIdsDelta(before: ["o1"], after: ["o1", "o2"])
        let entry = DrawingUndoEntry(
            drawingsDelta: nil,
            isUndone: false,
            defaultDelta: nil,
            textDefaultDelta: nil,
            hiddenOriginalIdsDelta: delta
        )
        #expect(entry.drawingsDelta == nil)
        #expect(entry.hiddenOriginalIdsDelta == delta)
        #expect(entry.isUndone == false)
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --package-path ios/Contracts --filter DrawingLayerSelectionAndUndoModelTests`
Expected: FAIL to compile (`DrawingLayer` not defined, `selectedLayer` / `revealingHiddenOriginals` / `setRevealingHiddenOriginals` / `hiddenOriginalIdsDelta` missing).

- [ ] **Step 3: Implement D209 in `DrawingSession.swift` and D211 model in `DrawingUndoEntry.swift`**

- In `DrawingSession.swift` (never in `Models.swift`):
  - Define `public enum DrawingLayer: Equatable, Sendable { case original, review }`.
  - Add `public private(set) var selectedLayer: DrawingLayer?` and `public private(set) var revealingHiddenOriginals: Bool = false`.
  - Add `internal func setRevealingHiddenOriginals(_ value: Bool) { revealingHiddenOriginals = value }` and `internal func resetReviewRevealOverride() { revealingHiddenOriginals = false }` (keeping `DrawingSession.swift`'s "所有 mutator 一律 internal" discipline intact; Task 2 coordinator lifecycle hooks call `resetReviewRevealOverride()`, and Task 6 UI callbacks call `setRevealingHiddenOriginals(_:)`).
  - Update `setSelection(id: DrawingID, panel: PanelId, layer: DrawingLayer? = nil)`, `setCommittedSelection(id: DrawingID, panel: PanelId, layer: DrawingLayer? = nil)`, and `private func assignSelection(id: DrawingID, panel: PanelId, layer: DrawingLayer? = nil)`:
    - Preserve `id:` first argument label (`DrawingAutoSelectSourceGuardTests` G2/G5) and keep `id`/`panel` non-Optional so existing D54/D82 `guard drawingModeActive, mode == ..., !id.isEmpty` preconditions stay untouched (documented compile-clean refinement over spec D209's vacuous `id == nil` sketch, as `clearSelection()` handles clearing).
    - Forward `layer: layer` into `assignSelection` where `selectedLayer = layer ?? .original`.
  - Update `clearSelection()` to also set `selectedLayer = nil`.
- In `DrawingUndoEntry.swift`:
  - Add `struct HiddenIdsDelta: Equatable, Sendable { let before: [DrawingID]; let after: [DrawingID] }` (intentionally keeping `internal` access inside internal `struct DrawingUndoEntry`, a compile-correct refinement over spec D211's `public` sketch).
  - Change `var drawingsDelta: DrawingsDelta?`, add `var hiddenOriginalIdsDelta: HiddenIdsDelta?`.
  - Keep explicit `init(drawingsDelta: DrawingsDelta? = nil, isUndone: Bool = false, defaultDelta: DrawingDefaultStyleDelta? = nil, textDefaultDelta: DrawingTextDefaultStyleDelta? = nil, hiddenOriginalIdsDelta: HiddenIdsDelta? = nil)` (documented trailing-parameter refinement over spec D211's 2nd-position sketch, preserving `TrainingEngine.swift:1798` positional-order invariant comment).
  - Update D101 header comment to note stack entries require `drawingsDelta != nil || hiddenOriginalIdsDelta != nil`.
- Compile-compatibility unwraps & source-guard sync at Task 1 boundary so `swift test` compiles and passes cleanly before Task 3:
  - In `TrainingEngine.swift:1867`: unwrap `if let d = entry.drawingsDelta { switch (d, direction) { ... } }`.
  - In `DrawingUndoStackTests.swift`: at `:17` (`topShape`) replace `guard let d = e.drawingUndoEntryForTesting?.drawingsDelta` with `guard let d = e.drawingUndoEntryForTesting.flatMap(\.drawingsDelta)`; at `:60,72,89,401,651` use optional pattern `guard case .replaced(...)? = e.drawingUndoEntryForTesting?.drawingsDelta` (matching `NodeDragCandidateTests.swift:767`).
  - In `NodeDragSourceGuardTests.swift` G12/G13 (`:261, :264, :282`): update the three sliced declaration anchors to `"func setSelection(id: DrawingID, panel: PanelId, layer: DrawingLayer? = nil) {"`, `"func setCommittedSelection(id: DrawingID, panel: PanelId, layer: DrawingLayer? = nil) {"`, and `"private func assignSelection(id: DrawingID, panel: PanelId, layer: DrawingLayer? = nil) {"`.

- [ ] **Step 4: Run tests to verify pass**

Run: `swift test --package-path ios/Contracts --filter "DrawingLayerSelectionAndUndoModelTests|DrawingSessionTests|DrawingSessionSourceGuardTests|DrawingUndoSourceGuardTests|DrawingAutoSelectSourceGuardTests|NodeDragSourceGuardTests"`
Expected: PASS (with existing XCTest source guards printing `Executed ... with 0 failures`).

- [ ] **Step 5: Commit**

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingSession.swift \
        ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingUndoEntry.swift \
        ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingEngine.swift \
        ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingUndoStackTests.swift \
        ios/Contracts/Tests/KlineTrainerContractsTests/ChartEngine/NodeDragSourceGuardTests.swift \
        ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingLayerSelectionAndUndoModelTests.swift
git commit -m "feat(drawing): add DrawingLayer selection state and HiddenIdsDelta undo model"
```

---

### Task 2: Review Persistence, Canonical `ReviewNetChange` & Atomic Empty-Clear (`clearArchive`)

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Persistence/ReviewArchiveRepository.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerPersistence/Internal/ReviewArchiveRepositoryImpl.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerPersistence/DefaultAppDB.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/PreviewFakes/InMemoryFakes.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator+Review.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/ReviewPersistenceTests.swift` (`SlowReviewArchiveRepo` + new P5 tests)
- Modify: `ios/Contracts/Tests/KlineTrainerPersistenceTests/CoordinatorDiskEvictionRedlineTests.swift` (`ThrowingMarkersArchiveProxy`)
- Create: `ios/Contracts/Tests/KlineTrainerPersistenceTests/ReviewEmptyClearSQLiteTests.swift`

**Interfaces:**
- Consumes: `DrawingSession.resetReviewRevealOverride()`.
- Produces: `ReviewArchiveRepository.clearArchive(recordId: Int64) throws`, injective `ReviewNetChange.changed(...)`, `commitReview` strict-empty clearing & lifecycle reveal-override reset.

- [ ] **Step 1: Write the failing tests**

Add collision & hide-only/empty-clear tests to `ReviewPersistenceTests.swift` and `ReviewEmptyClearSQLiteTests.swift`:
1. **`ReviewNetChange` collision immunity (true old-`fullKey` colliding pair)**:
   - Let `mid = "horizontal|0|false|1|3m|straight|solid|1|orange|hidden|false"`.
   - `d1`: `id = "A|\(mid)|B"`, `text = "C"` (with `toolType: .horizontal, anchors: [], isExtended: false, panelPosition: 0, revealTick: 1, period: .m3, lineSubType: .straight, lineStyle: .solid, thickness: 1, colorToken: .orange, labelMode: .hidden, locked: false, fontSize: 14, textColorToken: .orange, textForm: .plain, tailAnchor: nil`).
   - `d2`: `id = "A"`, `text = "B|\(mid)|C"` (with identical middle/trailing fields).
   - Under the pre-fix `|`-joined `fullKey`, `fullKey(d1) == fullKey(d2)` (returning `false` before fix); after length-prefix `lp` fix, `ReviewNetChange.changed(working: [d1], committed: [d2]) == true`.
2. **`ReviewNetChange` hide-only dirtiness**: empty drawings `[]` with `workingHiddenIds: ["O1"]` vs `committedHiddenIds: []` returns `true` (and order-insensitive `["O1", "O2"]` vs `["O2", "O1"]` returns `false`).
3. **`commitReview` strict-empty vs `hide-only` vs `unknownRaw` / `unknownTopLevel` (`ReviewEmptyClearSQLiteTests`)**:
   - Strict empty (`reviewDrawings == []`, `hiddenOriginalIds == []`, `unknownRaw == []`, `unknownTopLevel == []`) on a record with existing `saved` + `working` rows calls `clearArchive` -> `loadArchive(recordId:) == nil`, `reviewMarker(recordId:) == .none` (clears BOTH 「已复盘」 and 「复盘中」).
   - `hide-only` (`reviewDrawings == []`, `hiddenOriginalIds == ["O1"]`) commits via `commitSaved` -> `loadArchive(recordId:) != nil`, `reviewMarker(recordId:) == .saved` (NEVER cleared).
   - Unknown payload archive (`reviewDrawings == []`, `hiddenOriginalIds == []`, non-empty `unknownRaw` or `unknownTopLevel`) stays preserved (`reviewMarker == .saved`, unknown bytes intact).
4. **Lifecycle reveal reset**: entering `coordinator.review`, `resumePendingReview`, `backReview`, `endReviewSave`, `endReviewDiscard`, `abandonReview` sets `engine.drawingSession.revealingHiddenOriginals = false`.

- [ ] **Step 2: Run tests to verify failure**

Run: `swift test --package-path ios/Contracts --filter "ReviewPersistenceTests|ReviewEmptyClearSQLiteTests|CoordinatorDiskEvictionRedlineTests"`
Expected: FAIL (`clearArchive` not implemented / collision & empty-clear tests fail).

- [ ] **Step 3: Implement D214 across repository, SQLite impl, conformers, and coordinator**

- `ReviewArchiveRepository.swift`:
  - Declare local `func lp(_ s: String) -> String { "\(s.utf8.count):\(s)" }` inside `ReviewNetChange.changed` (mirroring `DrawingSignature.swift:17`) and replace separator-joined key strings with injective length-prefix encoding over `id`, `toolType`, `anchors`, `style`, `locked`, `text`, `tailAnchor`, multiplicity counts, and canonical `hiddenOriginalIds`.
  - Add `func clearArchive(recordId: Int64) throws` to `ReviewArchiveRepository` protocol.
- `ReviewArchiveRepositoryImpl.swift`:
  - Add `public static func clearArchive(_ db: Database, recordId: Int64) throws { try db.execute(sql: "DELETE FROM review_archive WHERE record_id = ?", arguments: [recordId]) }`.
- `DefaultAppDB.swift`:
  - Implement `public func clearArchive(recordId: Int64) throws { try performWrite { try ReviewArchiveRepositoryImpl.clearArchive($0, recordId: recordId) } }`.
- `InMemoryFakes.swift`, `SlowReviewArchiveRepo` (`ReviewPersistenceTests.swift:97`), `ThrowingMarkersArchiveProxy` (`CoordinatorDiskEvictionRedlineTests.swift:803`):
  - Implement `clearArchive(recordId: Int64) throws` clearing both `working` and `saved` entries for `recordId`.
- `TrainingSessionCoordinator+Review.swift`:
  - In `commitReview(engine:)`: check strict empty (`engine.reviewDrawings.isEmpty && engine.loadedReviewHiddenIds.isEmpty && engine.loadedReviewLossy.unknownRaw.isEmpty && engine.loadedReviewUnknownTopLevel.isEmpty`); if true call `try reviewArchiveRepo.clearArchive(recordId: recordId)` and reset baseline to empty/clean; else call ONLY `try reviewArchiveRepo.commitSaved(...)` (which already clears working columns atomically; no redundant `clearWorking`).
  - Call `engine.drawingSession.resetReviewRevealOverride()` inside `review`, `resumePendingReview`, `backReview`, `endReviewSave`, `endReviewDiscard`, `abandonReview` (wherever `engine` is received/reset).

- [ ] **Step 4: Run tests to verify pass**

Run: `swift test --package-path ios/Contracts --filter "ReviewPersistenceTests|ReviewEmptyClearSQLiteTests|CoordinatorDiskEvictionRedlineTests"`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/Persistence/ReviewArchiveRepository.swift \
        ios/Contracts/Sources/KlineTrainerPersistence/Internal/ReviewArchiveRepositoryImpl.swift \
        ios/Contracts/Sources/KlineTrainerPersistence/DefaultAppDB.swift \
        ios/Contracts/Sources/KlineTrainerContracts/PreviewFakes/InMemoryFakes.swift \
        ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator+Review.swift \
        ios/Contracts/Tests/KlineTrainerContractsTests/ReviewPersistenceTests.swift \
        ios/Contracts/Tests/KlineTrainerPersistenceTests/CoordinatorDiskEvictionRedlineTests.swift \
        ios/Contracts/Tests/KlineTrainerPersistenceTests/ReviewEmptyClearSQLiteTests.swift
git commit -m "feat(review-persistence): canonicalize ReviewNetChange and add atomic clearArchive"
```

---

### Task 3: `TrainingEngine` Review Routing, `reviewDrawingsRevision`, Hide/Unhide & Review Undo/Redo

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingEngine.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingUndoStackTests.swift` (N-O flip + hide/unhide + review delete undo tests)
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/TrainingEngineDrawingSessionTests.swift` (L12b title typo `"13"->"16"` + review lockout flip + D16/hide tests)
- Create: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/ReviewDrawingEngineTests.swift`

**Interfaces:**
- Consumes: `DrawingUndoEntry.HiddenIdsDelta`, `DrawingSession.selectedLayer`.
- Produces: `TrainingEngine.reviewDrawingsRevision: Int`, `TrainingEngine.setReviewOriginalHidden(_ id: DrawingID, hidden: Bool, recordUndo: Bool = true) -> Bool`, review-mode support across `appendReviewDrawing`, `removeReviewDrawing`, `deleteDrawing(id:)`, `updateDrawingStyle`, `setDrawingLocked`, `updateDrawingAnchor`, `updateDrawingAnchors`, `removeDrawingAnchor`, `editableTextDrawingIndex`, `updateDrawingText`, `updateDrawingTextStyle`, `updateDrawingTextGeometry`, `canUndoDrawing`, `canRedoDrawing`, `undoDrawing()`, `redoDrawing()`.

- [ ] **Step 1: Write the failing tests**

Create `ReviewDrawingEngineTests.swift` and update `DrawingUndoStackTests.swift` (`:411`, `:429` N-O tests):
1. `appendReviewDrawing` rejects IDs already in `engine.drawings` (D16) AND IDs already in `engine.reviewDrawings`; on success increments `reviewDrawingsRevision`.
2. `setReviewOriginalHidden("O1", hidden: true)` in `.review` adds `"O1"` to `loadedReviewHiddenIds`, increments `reviewDrawingsRevision`, leaves `drawings` & `drawingsRevision` untouched, and `undoDrawing()` / `redoDrawing()` toggles `"O1"` in `loadedReviewHiddenIds` while bumping `reviewDrawingsRevision`.
3. `setReviewOriginalHidden("REV1", hidden: true)` returns `false` when `"REV1"` is not in `engine.drawings` (cannot hide `.review` lines).
4. In `.review` mode: `updateDrawingStyle`, `setDrawingLocked`, `updateDrawingAnchor`, `updateDrawingAnchors`, `removeDrawingAnchor`, `updateDrawingText*`, `deleteDrawing(id:)` succeed for `reviewDrawings` IDs (leaving `drawings` untouched, bumping `reviewDrawingsRevision`), reject IDs belonging only to `drawings` (`.original`), and support single-step `undoDrawing()` / `redoDrawing()` — specifically testing `deleteDrawing(id:)` on a review line (ordinary + polyline node) followed by `undoDrawing()` restoring it!
5. Valid index passed to `removeReviewDrawing(at:)` removes the item, clears the undo stack, and bumps `reviewDrawingsRevision`; `setReviewLossy` clears the undo stack and bumps `reviewDrawingsRevision`.

- [ ] **Step 2: Run tests to verify failure**

Run: `swift test --package-path ios/Contracts --filter "ReviewDrawingEngineTests|DrawingUndoStackTests|TrainingEngineDrawingSessionTests"`
Expected: FAIL (`reviewDrawingsRevision`, `setReviewOriginalHidden` undefined; review mutators and undo/redo fail under old `flow.mode != .review` guards).

- [ ] **Step 3: Implement D210 & D211 engine support in `TrainingEngine.swift`**

- Add `public private(set) var reviewDrawingsRevision: Int = 0`.
- Fix `appendReviewDrawing`: add `!drawings.contains(where: { $0.id == drawing.id })`, increment `reviewDrawingsRevision += 1`.
- Fix `removeReviewDrawing(at index: Int)`: preserve `precondition(reviewDrawings.indices.contains(index), ...)` style, remove, `clearDrawingUndoStack()`, `reviewDrawingsRevision += 1`.
- Fix `setReviewLossy`: add `clearDrawingUndoStack()`, `reviewDrawingsRevision += 1` (note: this emits one benign `.onChange` autosave check on review entry where `isDirty == false` results in zero disk writes).
- Add `@discardableResult public func setReviewOriginalHidden(_ id: DrawingID, hidden: Bool, recordUndo: Bool = true) -> Bool` + `private func recordReviewHiddenUndoDelta(_ delta: DrawingUndoEntry.HiddenIdsDelta)`.
- Route mutators when `flow.mode == .review` to read/write `reviewDrawings` + `loadedReviewLossy` and bump `reviewDrawingsRevision += 1` (`drawings` MUST remain strictly untouched and read-only; L12 `locked: newLocked` MUST appear once in `TrainingEngine.swift`; `L12b` structural writes to `drawings` MUST stay at `16`):
  - `deleteDrawing(id:)` in `.review`: remove directly from `reviewDrawings` without calling `clearDrawingUndoStack()`, bump `reviewDrawingsRevision += 1`, and call `recordDrawingUndoDelta(.removed(before: removed, at: idx))`.
  - Remove `guard flow.mode != .review` from `canUndoDrawing`, `canRedoDrawing`, `undoDrawing()`, `redoDrawing()`; update `applyUndoEntry` to apply `drawingsDelta` on `reviewDrawings` (in `.review`) or `drawings` (otherwise), apply `hiddenOriginalIdsDelta` on `loadedReviewHiddenIds` (when `.review`), replay default deltas, and bump `reviewDrawingsRevision` or `drawingsRevision`.
- Update flipped tests in `DrawingUndoStackTests.swift` (`:411`, `:429`) and `TrainingEngineDrawingSessionTests.swift` (and fix `:1063` title string `"13"` -> `"16"`).

- [ ] **Step 4: Run tests to verify pass**

Run: `swift test --package-path ios/Contracts --filter "ReviewDrawingEngineTests|DrawingUndoStackTests|TrainingEngineDrawingSessionTests|DrawingUndoSourceGuardTests"`
Expected: PASS (`L12 == 1`, `L12b == 16`, `U-G1..U-G7` green).

- [ ] **Step 5: Commit**

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingEngine.swift \
        ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/ReviewDrawingEngineTests.swift \
        ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingUndoStackTests.swift \
        ios/Contracts/Tests/KlineTrainerContractsTests/TrainingEngineDrawingSessionTests.swift
git commit -m "feat(engine): support review drawing mutations, hide/unhide, and review undo/redo"
```

---

### Task 4: Cross-Platform Visibility, Layered Hit-Testing, Ghost Loupe & Read-Only Node Rendering

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/RenderStateBuilder.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingHitTester.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/KLineRenderState.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingNodeGeometry.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingNodeRenderer.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingLoupeGeometry.swift`
- Create: `ios/Contracts/Tests/KlineTrainerContractsTests/Render/ReviewRenderVisibilityAndReadOnlyNodeTests.swift`
- Modify (if needed for pixel test coverage): `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingNodeRendererTests.swift`

**Interfaces:**
- Consumes: `DrawingLayer`, `TrainingEngine.loadedReviewHiddenIds`, `TrainingEngine.reviewDrawings`.
- Produces:
  - `RenderStateBuilder.visibleDrawingsWithLayers(engine: TrainingEngine, panel: PanelId, tick: Int, revealingHiddenOriginals: Bool = false) -> (entries: [(drawing: DrawingObject, layer: DrawingLayer)], ghostDrawingIDs: Set<DrawingID>)`
  - `KLineRenderState.ghostDrawingIDs: Set<DrawingID> = []`, `KLineRenderState.selectedDrawingIsReadOnly: Bool = false`
  - `DrawingHitTester.firstHitLayered(in ordered: [(drawing: DrawingObject, layer: DrawingLayer)], point: CGPoint, mapper: CoordinateMapper, tools: [DrawingToolType: any DrawingTool]) -> (drawing: DrawingObject, layer: DrawingLayer)?`
  - `DrawingNodeGeometry.readOnlyAnchorMarks(for drawing: DrawingObject, mapper: CoordinateMapper, isVisible: Bool, maxAnchors: Int) -> [NodeMark]`
  - `DrawingNodeRenderer.readOnlyRingRGBA: AppColorRGBA` (`#8E8E93`), `DrawingNodeRenderer.drawReadOnly(ctx: CGContext, marks: [DrawingNodeGeometry.NodeMark], clipTo frame: CGRect, diameter: CGFloat = DrawingNodeGeometry.visualDiameter)`
  - `DrawingLoupeState.ghostDrawingIDs: Set<DrawingID> = []`, `DrawingLoupeLayout.buildState(..., ghostDrawingIDs: Set<DrawingID> = [])`, `DrawingLoupeLayout.buildPendingPolylineState(..., ghostDrawingIDs: Set<DrawingID> = [])`

- [ ] **Step 1: Write the failing tests**

Create `ReviewRenderVisibilityAndReadOnlyNodeTests.swift` and add a pure CG bitmap test in `DrawingNodeRendererTests.swift`:
1. Hidden `.original` drawing ID `"O1"` is excluded from `visibleDrawingsWithLayers(... revealingHiddenOriginals: false)` AND skipped by `firstHitLayered` (D40 Hit ≡ Render); with `revealingHiddenOriginals: true`, `"O1"` appears in `entries` as `.original`, appears in `ghostDrawingIDs`, and hits as `.original`.
2. Overlapping `.original` and `.review` lines at identical coordinates: `firstHitLayered` returns `.review` (top-most).
3. `visibleDrawingsWithLayers` preserves `belongsToPanel`, `revealTick <= tick`, `DrawingToolRegistry.tools` gate, `applyNodeDragOverride`, and `applyTextEditProjection` (so live drag/text previews remain projected and matched in `entries`).
4. `RenderStateBuilder.make` populates `ghostDrawingIDs` and sets `selectedDrawingIsReadOnly == true` iff `flow.mode == .review && selectedLayer == .original`; `makeNodelessDragPreview` resolves dragging `.cycle` / `.fib` from `reviewDrawings` in review mode.
5. `DrawingNodeGeometry.readOnlyAnchorMarks` produces anchor marks for `.cycle`, `.fib`, `.trend`, `.plain` `.text` (box anchor `anchors[0]`), and boxed `.text` (`anchors[0]` + `tailAnchor` when non-nil).
6. `DrawingNodeRenderer.drawReadOnly` draws `#8E8E93` `1.5pt` hollow strokes (center pixel remains background while ring perimeter pixel matches `#8E8E93` on pure CoreGraphics context).
7. `DrawingLoupeLayout.buildState` & `buildPendingPolylineState` propagate `ghostDrawingIDs`.

- [ ] **Step 2: Run tests to verify failure**

Run: `swift test --package-path ios/Contracts --filter "ReviewRenderVisibilityAndReadOnlyNodeTests|DrawingNodeRendererTests|RenderStateBuilderTests|DrawingLoupeGeometryTests|DrawingHitTesterTests"`
Expected: FAIL to compile (`visibleDrawingsWithLayers`, `firstHitLayered`, `readOnlyAnchorMarks`, `drawReadOnly`, `ghostDrawingIDs` missing).

- [ ] **Step 3: Implement Task 4 across the 6 cross-platform files**

- Implement `visibleDrawingsWithLayers` in `RenderStateBuilder.swift` applying all gates + `applyNodeDragOverride` + `applyTextEditProjection` cleanly (mapping projected `.original` vs `.review` and `.creating` `.review` entries without duplicating projection helpers), delegate `visibleDrawings` to it, update `make` to populate `ghostDrawingIDs` & `selectedDrawingIsReadOnly`, and update `makeNodelessDragPreview` for review mode (NO Track B changes!).
- Implement `DrawingHitTester.firstHitLayered` (keeping `firstHit` unchanged).
- Add defaulted `ghostDrawingIDs` and `selectedDrawingIsReadOnly` to `KLineRenderState`.
- Add `readOnlyAnchorMarks` in `DrawingNodeGeometry.swift` (handling `.text` box + tail and `toolsWithoutNodes`).
- Add `readOnlyRingRGBA` (`#8E8E93`) + pure CoreGraphics `drawReadOnly` in `DrawingNodeRenderer.swift` (NO `import UIKit`!).
- Add `ghostDrawingIDs: Set<DrawingID> = []` to `DrawingLoupeState`, `buildState`, and `buildPendingPolylineState` in `DrawingLoupeGeometry.swift`.

- [ ] **Step 4: Run tests to verify pass**

Run: `swift test --package-path ios/Contracts --filter "ReviewRenderVisibilityAndReadOnlyNodeTests|DrawingNodeRendererTests|RenderStateBuilderTests|DrawingLoupeGeometryTests|DrawingHitTesterTests|KLineRenderStateTests|DrawingNodeGeometryTests"`
Expected: PASS on host SwiftPM (including CoreGraphics pixel test).

- [ ] **Step 5: Commit**

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/Render/RenderStateBuilder.swift \
        ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingHitTester.swift \
        ios/Contracts/Sources/KlineTrainerContracts/Render/KLineRenderState.swift \
        ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingNodeGeometry.swift \
        ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingNodeRenderer.swift \
        ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingLoupeGeometry.swift \
        ios/Contracts/Tests/KlineTrainerContractsTests/Render/ReviewRenderVisibilityAndReadOnlyNodeTests.swift \
        ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingNodeRendererTests.swift
git commit -m "feat(render): add layered hit-testing, loupe/canvas ghost state, and read-only node rendering"
```

---

### Task 5: `DrawingEditRouter` Two-Layer Permissions & Review Routing

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingEditRouter.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingEditRouterTests.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingCommitRouteTests.swift` (`:65`)
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/PolylineDraftRouterTests.swift` (`:345`)
- Create: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/ReviewDrawingEditRouterTests.swift`

**Interfaces:**
- Consumes: `RenderStateBuilder.visibleDrawingsWithLayers`, `DrawingHitTester.firstHitLayered`, `TrainingEngine.setReviewOriginalHidden`, `DrawingSession.selectedLayer`, `DrawingSession.revealingHiddenOriginals`.
- Produces:
  - `DrawingEditRouter.isReadOnlySelection(engine: TrainingEngine) -> Bool`
  - `DrawingEditRouter.typeButtonEnabled(engine: TrainingEngine) -> Bool`
  - `DrawingEditRouter.hideButtonEnabled(engine: TrainingEngine) -> Bool`
  - `DrawingEditRouter.hideButtonShowsUnhide(engine: TrainingEngine) -> Bool`
  - `DrawingEditRouter.bulkHideMenuEnabled(engine: TrainingEngine) -> Bool`
  - `DrawingEditRouter.toggleHideSelectedOriginal(engine: TrainingEngine) -> Bool`
  - Review-enabled `handleSelectTap`, `routeAndSelect`, `finishPolylineDraft`, `lockButtonEnabled`, `deleteButtonEnabled`, `confirmDeleteSelected`, `confirmDeleteSelectedPolylineNode`, `undo`, `redo`, `commitOrCancelTextEdit`, `applyPanelStyleMutation`, `applyPanelTextStyleMutation`, `nodeDragPreconditions`.

- [ ] **Step 1: Write the failing tests**

Create `ReviewDrawingEditRouterTests.swift` and update legacy D34/D84 review lockout assertions (`DrawingCommitRouteTests.swift:65`, `PolylineDraftRouterTests.swift:345`, `DrawingEditRouterTests.swift`):
1. `handleSelectTap` in `.review`:
   - Hits `.original` -> sets `selectedLayer == .original`; blocks text edit even when hitting `.text`; disables `typeButtonEnabled`, `lockButtonEnabled`, `deleteButtonEnabled`, `nodeDragPreconditions`, `applyPanelStyleMutation`, `applyPanelTextStyleMutation`; enables `hideButtonEnabled == true` (`hideButtonShowsUnhide == false`); `toggleHideSelectedOriginal` hides it, bumps `reviewDrawingsRevision`, clears orphaned selection, and `undo` restores it cleanly!
   - With `revealingHiddenOriginals == true`, tapping revealed hidden `.original` sets `hideButtonEnabled == true` & `hideButtonShowsUnhide == true`; `toggleHideSelectedOriginal` unhides it from `loadedReviewHiddenIds`, keeps `revealingHiddenOriginals == true`, and can be undone/redone!
   - Hits `.review` -> sets `selectedLayer == .review`; enables `typeButtonEnabled`, `lockButtonEnabled`, `deleteButtonEnabled` (`!locked`), `nodeDragPreconditions`, style edit, text inline edit (`!locked`), `hideButtonEnabled == false`.
   - With nothing selected -> `typeButtonEnabled == true`, `lockButtonEnabled == false`, `deleteButtonEnabled == false`, `hideButtonEnabled == false`, `bulkHideMenuEnabled == true`.
2. `routeAndSelect` & `finishPolylineDraft` in `.review` auto-select newly committed `.review` line with `selectedLayer == .review`.
3. Deleting unlocked `.review` line (and polyline single-node deletion) removes from `reviewDrawings`, updates selection/revision, and can be undone via `DrawingEditRouter.undo(engine:)`.

- [ ] **Step 2: Run tests to verify failure**

Run: `swift test --package-path ios/Contracts --filter "ReviewDrawingEditRouterTests|DrawingEditRouterTests|DrawingCommitRouteTests|PolylineDraftRouterTests"`
Expected: FAIL under existing `flow.mode != .review` blocks.

- [ ] **Step 3: Implement D213 & D211 router logic in `DrawingEditRouter.swift`**

- Add read-only helper checking `engine.flow.mode == .review && engine.drawingSession.selectedLayer == .original`.
- Lift `flow.mode != .review` guards across `editableIgnoringGeometry`, `activePolylineDraftSession`, `deletableIgnoringGeometry`, `commitOrCancelTextEdit`, `routeAndSelect` (updating step③ `wasPresent` at `:635` for review), `lockableIgnoringGeometry`, `handleSelectTap` (calling `visibleDrawingsWithLayers(..., revealingHiddenOriginals: session.revealingHiddenOriginals)` + `firstHitLayered`, passing explicit `layer:` to `session.setSelection(id: hit.id, panel: panel, layer: hit.layer)` — preserving G5's single `setSelection` site and G2's single `setCommittedSelection` site in `routeAndSelect` — and never calling `beginTextEditing` on `.original`), `undo`, `redo`, and `nodeDragPreconditions`.
- Keep `syncSelectionByState` verifying membership across `(reviewDrawings -> .review, visible/revealed drawings -> .original)` and preserve `DrawingAutoSelectSourceGuardTests` single-call-site invariants (`setCommittedSelection(id:` once, `setSelection(id:` once in router).
- Implement `isReadOnlySelection`, `typeButtonEnabled`, `hideButtonEnabled`, `hideButtonShowsUnhide`, `bulkHideMenuEnabled`, `toggleHideSelectedOriginal` (single authoritative router predicate layer).
- Update flipped tests in `DrawingCommitRouteTests.swift`, `PolylineDraftRouterTests.swift`, and `DrawingEditRouterTests.swift`.

- [ ] **Step 4: Run tests to verify pass**

Run: `swift test --package-path ios/Contracts --filter "ReviewDrawingEditRouterTests|DrawingEditRouterTests|DrawingCommitRouteTests|PolylineDraftRouterTests|DrawingAutoSelectSourceGuardTests|DrawingUndoSourceGuardTests|NodeDragSourceGuardTests"`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingEditRouter.swift \
        ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/ReviewDrawingEditRouterTests.swift \
        ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingEditRouterTests.swift \
        ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingCommitRouteTests.swift \
        ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/PolylineDraftRouterTests.swift
git commit -m "feat(router): enable two-layer review drawing routing and read-only original gates"
```

---

### Task 6: Canvas, Loupe, Unified Review UI Shell (`DrawingBottomBar` + `ReviewBulkHideMenu`), & Autosave Trigger

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/KLineView.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/KLineView+Drawing.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/DrawingLoupeView.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/ChartContainerView.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/DrawingModeBar.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingView.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Render/ChartContainerViewDrawingSessionTests.swift` (`:198–223`)
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Render/DrawingInteractionUISourceGuardTests.swift` (`:70`, `:110`, `:378`, `:389`)
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingSessionSourceGuardTests.swift` (`:197–205` G5 needle list)
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Render/TrainingViewShellSourceGuardTests.swift` (`:24`, `:34`, `:157`)
- Create: `ios/Contracts/Tests/KlineTrainerContractsTests/Render/ReviewDrawingIntegrationUITests.swift` (UIKit-gated Catalyst tests + host source guards for 6-key + `⚙`, long-press independence, `reviewDrawingsRevision` trigger)

**Interfaces:**
- Consumes: `KLineRenderState.ghostDrawingIDs`, `KLineRenderState.selectedDrawingIsReadOnly`, `DrawingLoupeState.ghostDrawingIDs`, `DrawingEditRouter` layer predicates/toggles.
- Produces: UI-wired `0.30` alpha ghost canvas+loupe rendering, `#8E8E93` `1.5pt` hollow ring selection rendering, unified review `DrawingBottomBar` (`[类型][🔒][🗑][↩][↪][隐藏/显示] <Spacer> [⚙]`) + `ReviewBulkHideMenu`, unified `TrainingView` review drawing shell, and `.onChange(of: engine.reviewDrawingsRevision)` autosave trigger.

- [ ] **Step 1: Write the failing tests**

Create `ReviewDrawingIntegrationUITests.swift` and update existing UI/source-guard tests:
1. Re-baseline & replace D19/D34 guards cleanly while strengthening invariants:
   - `ChartContainerViewDrawingSessionTests.swift`: `.review` tap in `.select` hits `.review` (mutable) vs `.original` (read-only, cannot drag nodes).
   - `DrawingSessionSourceGuardTests.swift` (`G5`): verify `selectedLayer`, `revealingHiddenOriginals` (on `drawingSession`), AND `reviewDrawingsRevision`, `loadedReviewHiddenIds` (on `engine`) are all read BEFORE `guard bounds.width > 0` in `ChartContainerView.rebuildRenderState`.
   - `DrawingInteractionUISourceGuardTests.swift`: re-baseline `:70` (unified shell), `:110` (`DrawingBottomBar` has 6 base trading buttons + optional review 7th button Key 6 `隐藏/显示` + 4-key `PolylineDraftBottomBar`), and `:378/:389` (`G4b` exact `stylePanelWillBeVisible` predicate enabling review while excluding read-only `.original`).
   - `TrainingViewShellSourceGuardTests.swift`: update `:24/:34` for unified `showsDrawingShell` (`DrawingBottomBar`/`PolylineDraftBottomBar` shared across trading & review, `showsFloatingDrawingTool` retired) and `:157` (`onChange(of: engine.reviewDrawingsRevision)` present, `.onChange(of: engine.reviewDrawings.count)` absent).
2. Add behavioral UIKit/CoreGraphics tests (`#if canImport(UIKit)`):
   - Loupe renders `ghostDrawingIDs` at `0.30` alpha when `revealingHiddenOriginals == true`.
   - Key 6 long-press gesture host does NOT apply `.disabled(!hideTapEnabled)` on the long-press container so `[全部显示] / [全部隐藏]` stays reachable even when nothing or `.review` is selected.
   - Dragging a `.review` line succeeds while dragging an `.original` line is blocked in `ChartContainerView`.

- [ ] **Step 2: Run tests to verify failure**

Run: `swift test --package-path ios/Contracts --filter "DrawingInteractionUISourceGuardTests|DrawingSessionSourceGuardTests|TrainingViewShellSourceGuardTests|ReviewDrawingIntegrationUITests"`
Expected: FAIL on un-updated source/UI wiring.

- [ ] **Step 3: Implement Task 6 across Render & UI files (strictly preserving Track B / Track C isolation)**

- `KLineView.swift` & `KLineView+Drawing.swift`:
  - Add `ghostDrawingIDs: Set<DrawingID> = []` to `KLineView.drawDrawings(...)`, wrapping any drawing ID in `ghostDrawingIDs` with `ctx.saveGState(); ctx.setAlpha(0.30); ... ctx.restoreGState()`.
  - In `draw(_:)`, pass `renderState.ghostDrawingIDs`.
  - In `drawSelectionNodes`, branch on `state.selectedDrawingIsReadOnly`: compute `DrawingNodeGeometry.readOnlyAnchorMarks(...)` and call `DrawingNodeRenderer.drawReadOnly(...)`.
- `DrawingLoupeView.swift`:
  - Forward `state.ghostDrawingIDs` into `KLineView.drawDrawings(...)`.
- `ChartContainerView.swift`:
  - Read `engine.drawingSession.selectedLayer`, `engine.drawingSession.revealingHiddenOriginals`, `engine.reviewDrawingsRevision`, and `engine.loadedReviewHiddenIds` BEFORE `guard bounds.width > 0` in `rebuildRenderState` (**G5**).
  - Lift `engine.flow.mode != .review` blocks in `handleDrawingTap` (`.draw` text creation and `.select` tap).
  - Update `committedDraggableDrawing` to search `engine.reviewDrawings` in `.review` mode and guard `drawingSession.selectedLayer != .original`.
  - Pass `view.renderState.ghostDrawingIDs` at `:733–773` into both `DrawingLoupeLayout.buildState` and `buildPendingPolylineState`.
- `DrawingModeBar.swift`:
  - Add `typeEnabled: Bool = true`, `showsHideKey: Bool = false`, `hideKeyShowsUnhide: Bool = false`, `hideTapEnabled: Bool = false`, `bulkHideMenuEnabled: Bool = false`, `onToggleHide`, `onRevealAllOriginals`, `onHideAllOriginals`.
  - Layout in review (`showsHideKey == true`): `[类型] [🔒] [🗑] [↩] [↪] [隐藏/显示] <Spacer> [⚙]` (7 buttons); trading (`showsHideKey == false`): 6 buttons unchanged.
  - Gate `[类型]` on `.disabled(!typeEnabled)`.
  - Render Key 6 short-tap (`hideTapEnabled` visual/action gate) inside a non-`.disabled` outer container with `.onLongPressGesture` gated by `bulkHideMenuEnabled` presenting `ReviewBulkHideMenu` (`[全部显示]`, `[全部隐藏]`).
- `TrainingView.swift` (NO `topBar` Track B indicator slot edits!):
  - Define `showsDrawingShell` (`showsTradeButtons || engine.flow.mode == .review`), update `topBar` `画图`/`退出` buttons so both trading and review share entry/exit chrome cleanly (while keeping review `结束` -> `ReviewEndPrompt` intact when `!isDrawingActive`), and retire `showsFloatingDrawingTool` from `TrainingView.swift` (retaining `DrawingToolFloatingView.swift` unmounted so `DrawingSessionSourceGuardTests.collapsedFloatingButtonReactsToDrawingActive` at `:209` remains green without unrelated file deletion).
  - Wire review Key 6 `onRevealAllOriginals` / `onHideAllOriginals` callbacks to `engine.drawingSession.setRevealingHiddenOriginals(true)` / `setRevealingHiddenOriginals(false)`.
  - Update `stylePanelWillBeVisible` to `showsDrawingShell && isDrawingActive && typeRowExpanded && !engine.drawingSession.isPolylineDraftActive && !engine.drawingSession.isTextEditingActive && !DrawingEditRouter.isReadOnlySelection(engine: engine)`.
  - Update bottom bar switch (`if showsDrawingShell && isDrawingActive { PolylineDraftBottomBar / DrawingBottomBar(...) } else if showsTradeButtons { TradeActionBar } else if showsReviewControls { ReviewControlBar }`), `DrawingSettingsPopover` (`+ DrawingSnapLoupeControlsView`, `!isReview` gate removed), and `showsTextInputBar` (`showsDrawingShell && isDrawingActive && engine.drawingSession.isTextEditingActive`).
  - Replace `.onChange(of: engine.reviewDrawings.count)` at `:535` with `.onChange(of: engine.reviewDrawingsRevision)`.

- [ ] **Step 4: Run tests to verify pass**

Run: `swift test --package-path ios/Contracts`
Expected: ALL host tests & XCTest source guards PASS (`with 0 failures`).

- [ ] **Step 5: Commit**

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/Render/KLineView.swift \
        ios/Contracts/Sources/KlineTrainerContracts/Render/KLineView+Drawing.swift \
        ios/Contracts/Sources/KlineTrainerContracts/Render/DrawingLoupeView.swift \
        ios/Contracts/Sources/KlineTrainerContracts/Render/ChartContainerView.swift \
        ios/Contracts/Sources/KlineTrainerContracts/UI/DrawingModeBar.swift \
        ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingView.swift \
        ios/Contracts/Tests/KlineTrainerContractsTests/Render/ChartContainerViewDrawingSessionTests.swift \
        ios/Contracts/Tests/KlineTrainerContractsTests/Render/DrawingInteractionUISourceGuardTests.swift \
        ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingSessionSourceGuardTests.swift \
        ios/Contracts/Tests/KlineTrainerContractsTests/Render/TrainingViewShellSourceGuardTests.swift \
        ios/Contracts/Tests/KlineTrainerContractsTests/Render/ReviewDrawingIntegrationUITests.swift
git commit -m "feat(ui): wire P5 review 6-key drawing bar, ghost canvas/loupe, and revision autosave"
```

---

### Task 7: Full Verification Gate, Catalyst Baseline Sync & Parallel Isolation Audit

**Files:**
- Potentially update (only if baseline hash/list requires sync): `.github/scripts/catalyst-gate*` (verify with `catalyst-gate.test.sh`)

**Interfaces:**
- Consumes: complete P5 changes from Tasks 1–6.
- Produces: verified clean host, Catalyst, iOS build, quality-check, and Track B/C isolation evidence.

- [ ] **Step 1: Run full host `swift test`**

Run: `swift test --package-path ios/Contracts`
Expected: PASS (0 failures across Swift Testing and XCTest suites).

- [ ] **Step 2: Run Mac Catalyst tests & Catalyst gate scripts**

Run:
```bash
bash .github/scripts/catalyst-gate.sh
bash .github/scripts/catalyst-gate.test.sh
```
(Plus direct Mac Catalyst `xcodebuild test` invocation covering UIKit-gated tests including `ChartContainerViewDrawingSessionTests` and `ReviewDrawingIntegrationUITests`.)
Expected: PASS cleanly (sync Catalyst gate baseline only if `catalyst-gate.sh` flags intentional new/renamed UIKit test files, then re-run both scripts).

- [ ] **Step 3: Run iOS app build & Swift quality check**

Run:
```bash
./scripts/quality-check.sh --swift
xcodebuild -project ios/KlineTrainer.xcodeproj -scheme KlineTrainer -destination 'generic/platform=iOS Simulator' build
```
Expected: PASS with 0 errors.

- [ ] **Step 4: Audit Track B / Track C parallel isolation**

Run: `git diff --name-only origin/main`
Expected: ZERO changes in `Geometry.swift`, `ChartPanelFrames*`, `KLineView+Candles.swift`, `KLineView+Volume.swift`, `KLineView+MACD.swift`, `SettingsStore.swift`, `SettingsPanel*`, `Models.swift`, `TickEngine.swift`, `TrainingSetPeriodSemantics.swift`, `PartialAggregateCandle.swift`, `AxisGridLayout.swift`, `TradeActionBar.swift`, `CrosshairSidebarContent.swift`, `backend/**`, `CONTRACT_VERSION`, or DB migration files.

- [ ] **Step 5: Commit baseline sync (if any)**

```bash
git status
```
Commit any intentional Catalyst baseline update cleanly before Pre-PR Review.
