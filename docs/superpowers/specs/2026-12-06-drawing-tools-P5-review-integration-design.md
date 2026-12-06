# Drawing P5 — Review Mode Full Integration Design Spec (§12 & D5–D19)

- **Branch**: `feat/drawing-p5-review-integration` (branched from `origin/main` `26c6653f`)
- **Parent Design**: [2026-07-04-drawing-tools-expansion-design.md](2026-07-04-drawing-tools-expansion-design.md) (§7, §11.2, §11.4, §11.5, §12, §15 P5, Decisions D5–D7, D12–D22)
- **Visual Mockup**: [2026-07-03-drawing-tools-expansion.html](../mockups/2026-07-03-drawing-tools-expansion.html)
- **Decision Range**: **D209 – D217** (continues after `D208` in [2026-12-05-drawing-polyline-draft-node-drag-design.md](2026-12-05-drawing-polyline-draft-node-drag-design.md))
- **Workflow / Governance**: W3 Full (`Workflow Routing V1.0.0`, `Review Routing V1.7.1`, `engineering-quality`, `Superpowers`)

---

## Scope, Constraints & Parallel Isolation

### In Scope
1. Lift P1–P4 stage gates (D19 / D34 / D84) blocking drawing interaction, styling, editing, deletion, undo/redo, and review drawing shell controls during `.review` mode.
2. Enable two-layer hit testing & strict per-layer authorization (`original` = read-only + hide/show only; `review` = full create/edit/style/lock/delete/undo/redo).
3. Support single-line persistent hide/unhide (`loadedReviewHiddenIds`) with undo/redo & immediate autosave, plus UI-only bulk reveal/hide (`[全部显示] / [全部隐藏]`) that renders hidden originals as `0.30` alpha ghosts and leaves persistence/dirty-state untouched.
4. Harden `ReviewNetChange` canonical key encoding, wire `removeReviewDrawing` + `reviewDrawingsRevision` autosave trigger, and close §12.4 atomic empty-clear (`clearArchive`) while strictly preserving `hide-only`, `unknownRaw`, and `unknownTopLevel`.

### Hard Non-Goals & Schema Invariants
- **Zero SQLite migrations** (`review_archive` schema unchanged).
- **Zero `CONTRACT_VERSION` changes**.
- **Zero on-disk JSON key or shape changes**: `ReviewArchiveWrapper` remains `{"drawings":[...],"hiddenIds":[...], ...unknownTopLevel}` plus bare-array legacy fallback, preserving `LossyDrawingArray.unknownRaw`, `knownFutureFieldPayloads`, `knownFutureEnumPayloads`, and `unknownTopLevel`.

### Parallel Track Isolation (Strictly Forbidden Files)
- **Track B (`B2` Indicators) — DO NOT MODIFY**:
  `Geometry.swift`, `ChartPanelFrames`, `KLineView+Candles.swift`, `KLineView+Volume.swift`, `KLineView+MACD.swift`, `SettingsStore.swift`, `SettingsPanel*`.
  - In `RenderStateBuilder.swift`: modify ONLY drawing filtering, layer-tagged visibility, ghost tracking, nodeless drag preview lookup, and read-only selection projection.
  - In `TrainingView.swift`: modify ONLY review drawing shell entry, `DrawingBottomBar` / `PolylineDraftBottomBar` + bulk hide menu, overlays, and review autosave trigger (do NOT touch top bar indicator slots).
- **Track C (`C1.5` v3-iOS) — DO NOT MODIFY**:
  `Models.swift` (do NOT add `DrawingLayer` here), `TickEngine.swift`, `TrainingSetPeriodSemantics.swift`, `PartialAggregateCandle.swift`, `AxisGridLayout.swift`, `TradeActionBar.swift`, `CrosshairSidebarContent.swift`, `backend/**`, `CONTRACT_VERSION`.

---

## §0 Context, Confirmed Decisions & Approach Comparison

### Confirmed Product / UX Decisions
1. **Ghost Visual & Read-Only Selection Visual (1A)**:
   - Outside 「全部显示」, IDs in `loadedReviewHiddenIds` are neither rendered nor hit-testable (D40: hit ≡ render).
   - Inside UI-only 「全部显示」 (`revealingHiddenOriginals == true`), hidden original drawings are both hit-testable (as `.original`) and rendered via `CGContext` `setAlpha(0.30)` across all 11 drawing tools (propagated identically through `DrawingLoupeState` to `DrawingLoupeView`, requiring zero edits to individual tool renderers).
   - Selecting any `.original` drawing shows non-draggable hollow gray rings (`#8E8E93`, 1.5pt stroke, no fill) at its anchor positions—never solid draggable handles and never a chart-occluding floating badge.
   - **Sanctioned Mockup Divergence Note**: The earlier HTML mockup rendered hidden originals as dashed `#8E8E93` `1.2pt` lines at `0.28` opacity; the `0.30`-alpha `CGContext` ghost + `1.5pt` `#8E8E93` hollow anchor rings specified here is explicitly sanctioned by user-confirmed Rule 1A and must not be reverted to dashed gray lines.
2. **Single-Line Hide/Show Undo Scope (2A)**:
   - Single-line Hide / Unhide enters the existing depth-1 `DrawingUndoEntry` stack via an optional `hiddenOriginalIdsDelta`, restoring `loadedReviewHiddenIds` and bumping `reviewDrawingsRevision` to trigger autosave.
   - Bulk UI-only 「全部显示 / 全部隐藏」 NEVER enters the undo stack, NEVER modifies `loadedReviewHiddenIds`, NEVER dirties `ReviewNetChange`, and NEVER increments `reviewDrawingsRevision` or triggers autosave (D17).
3. **Strict Forward-Preserving Empty-Clear Criterion (3A)**:
   - On `commitReview(engine:)`, clear the entire archive row atomically (`clearArchive`, clearing both `saved`「已复盘」 and `working`「复盘中」) **only when**:
     `reviewDrawings.isEmpty && loadedReviewHiddenIds.isEmpty && loadedReviewLossy.unknownRaw.isEmpty && loadedReviewUnknownTopLevel.isEmpty`.
   - Any `hide-only` session (`reviewDrawings.isEmpty && !loadedReviewHiddenIds.isEmpty`) or any archive preserving `unknownRaw` or `unknownTopLevel` proceeds through `commitSaved` (which atomically clears working columns) and is never discarded.

### Architectural Approach Comparison
- **Selected Approach: Explicit `DrawingLayer` on `DrawingSession` + Mode-Routed Storage in `TrainingEngine`**
  - Keep `engine.drawings` strictly read-only in `.review` mode and store review additions/edits in `engine.reviewDrawings` + `engine.loadedReviewHiddenIds`.
  - Track the selected drawing's provenance explicitly as `DrawingLayer?` (`.original` vs `.review`) in `DrawingSession.swift` (avoiding `Models.swift` and avoiding fragile ID re-derivation across UI/router helpers, while enforcing D16 cross-layer ID uniqueness on append).
- **Rejected Alternatives**:
  - *Merging `drawings` + `reviewDrawings` into a single array during review*: breaks persistence separation, risks accidental mutation of original training drawings (D5 violation), and complicates `U-G4` / `L12` / `L12b` source guards.
  - *Deriving layer ad-hoc by searching arrays at every call site*: duplicates search logic across `TrainingView`, `DrawingModeBar`, `DrawingEditRouter`, and `ChartContainerView`, risking inconsistent permission checks.

---

## §1 Detailed Design (D209 – D217)

### D209 — `DrawingLayer` & `DrawingSession` Layered Selection Model
- **File**: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingSession.swift` (NOT `Models.swift`).
- Define:
  ```swift
  public enum DrawingLayer: Equatable, Sendable {
      case original
      case review
  }
  ```
- Extend `DrawingSession`:
  - `public private(set) var selectedLayer: DrawingLayer?`
  - `public var revealingHiddenOriginals: Bool = false` (UI-only bulk reveal toggle, D17)
  - Update `setSelection(id:panel:layer:)` and `setCommittedSelection(id:panel:layer:)`:
    - Default `layer: DrawingLayer? = nil` for backward compatibility; when `id == nil`, enforce `selectedPanel = nil` and `selectedLayer = nil`; when `id != nil` and `layer == nil`, default to `.original` in non-review (all committed review callers must pass explicit `.original` or `.review`).
  - Update `clearSelection()`: clears `selectedDrawingID = nil`, `selectedPanel = nil`, `selectedLayer = nil`, `selectedNodeIndex = nil`.
  - Add `resetReviewRevealOverride()` (called on review enter/resume/exit/mode change) setting `revealingHiddenOriginals = false`.

### D210 — `TrainingEngine` Review Routing, `reviewDrawingsRevision`, Hide/Unhide & D16 Uniqueness
- **File**: `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingEngine.swift`
- **Revision Counter**: Add `public private(set) var reviewDrawingsRevision: Int = 0` on `TrainingEngine`, incremented on every persisted review state mutation (`appendReviewDrawing`, `removeReviewDrawing`, review-mode `deleteDrawing`/`updateDrawingStyle`/`setDrawingLocked`/`updateDrawingAnchor`/`updateDrawingAnchors`/`removeDrawingAnchor`/`updateDrawingText*`, `setReviewOriginalHidden`, `setReviewLossy`, and review `applyUndoEntry`).
- **D16 Cross-Layer ID Uniqueness**:
  - In `appendReviewDrawing(_ drawing: DrawingObject) -> Bool`: guard `!drawing.id.isEmpty`, `!drawings.contains(where: { $0.id == drawing.id })`, and `!reviewDrawings.contains(where: { $0.id == drawing.id })`. Append to `reviewDrawings`, bump `reviewDrawingsRevision += 1`.
- **Delete & Undo Ordering Pin**:
  - `deleteDrawing(id:)` in `.review` mode locates `idx` in `reviewDrawings`, removes it directly via `reviewDrawings.remove(at: idx)` (WITHOUT calling `clearDrawingUndoStack()`), bumps `reviewDrawingsRevision += 1`, and calls `recordDrawingUndoDelta(.removed(before: removed, at: idx))` so single-step deletion undo/redo works cleanly.
  - Public `removeReviewDrawing(at index: Int)` remains the low-level non-undoable index removal helper (mirroring `deleteDrawing(at:)` vs `deleteDrawing(id:)`): traps on out-of-bounds via `precondition` (matching `TrainingEngine.swift:1550–1553`), removes from `reviewDrawings`, calls `clearDrawingUndoStack()`, and bumps `reviewDrawingsRevision += 1`.
- **Clean Undo Boundary on Archive Reload**:
  - In `setReviewLossy(_:hiddenIds:unknownTopLevel:)`: update `loadedReviewLossy`, `loadedReviewHiddenIds`, `loadedReviewUnknownTopLevel`, call `clearDrawingUndoStack()`, and bump `reviewDrawingsRevision += 1`.
- **Single-Line Hide / Unhide**:
  - Add `@discardableResult public func setReviewOriginalHidden(_ id: DrawingID, hidden: Bool, recordUndo: Bool = true) -> Bool`:
    - Guard `flow.mode == .review`, `!id.isEmpty`, `drawings.contains(where: { $0.id == id })`.
    - Compute `before = loadedReviewHiddenIds`.
    - Compute `after`: if `hidden`, append `id` if `!before.contains(id)`; if `!hidden`, `before.filter { $0 != id }`.
    - If `after == before`, return `false`.
    - Assign `loadedReviewHiddenIds = after`, bump `reviewDrawingsRevision += 1`.
    - If `recordUndo`, call `recordReviewHiddenUndoDelta(.init(before: before, after: after))`.
    - Return `true`.
  - Keep `recordDrawingUndoDelta(_ delta: DrawingUndoEntry.DrawingsDelta)` unchanged for `performDrawingAction` / `DrawingActionScope`, and add `private func recordReviewHiddenUndoDelta(_ delta: DrawingUndoEntry.HiddenIdsDelta)`: fail-closed abort (`drawingActionScope?.aborted = true`) if `drawingActionScope != nil`; otherwise assign `drawingUndoEntry = DrawingUndoEntry(drawingsDelta: nil, hiddenOriginalIdsDelta: delta, isUndone: false)`.
- **Unified Write-Target Routing & Source-Guard Compliance**:
  - All drawing mutators (`deleteDrawing(id:)`, `updateDrawingStyle`, `setDrawingLocked`, `updateDrawingAnchor`, `updateDrawingAnchors`, `removeDrawingAnchor`, `editableTextDrawingIndex`, `updateDrawingText`, `updateDrawingTextStyle`, `updateDrawingTextGeometry`, `routeDrawingCommit`) remove the blanket `guard flow.mode != .review` block:
    - When `flow.mode == .review`, they read/mutate **only `reviewDrawings` + `loadedReviewLossy`** and bump **`reviewDrawingsRevision`** (`drawings` remains untouched and read-only).
    - When `flow.mode != .review`, they preserve exact existing behavior on `drawings` + `loadedDrawingsLossy` + `drawingsRevision`.
  - **L12 & L12b Source-Guard Preservation (`TrainingEngineDrawingSessionTests.swift:1041, :1063`)**:
    - `setDrawingLocked` MUST keep the non-passthrough `locked: newLocked` copy expression appearing **once** inside `TrainingEngine.swift` (mutate local `var updated = targetList[idx]` with the single `locked: newLocked` literal, then assign back to `reviewDrawings` or `drawings` based on `flow.mode == .review`).
    - Because review-mode mutators write only to `reviewDrawings` and never add structural write sites to `drawings`, `L12b`'s exhaustive count of 16 structural `drawings` write sites and `U-G4` stay unchanged.

### D211 — `DrawingUndoEntry` & Review Mode Undo/Redo
- **Files**: `DrawingUndoEntry.swift`, `TrainingEngine.swift`, `DrawingEditRouter.swift`
- Extend `DrawingUndoEntry` in `DrawingUndoEntry.swift` (and update D101 invariant comments so entries carry either `drawingsDelta != nil` OR `hiddenOriginalIdsDelta != nil`):
  ```swift
  public struct HiddenIdsDelta: Equatable, Sendable {
      public let before: [DrawingID]
      public let after: [DrawingID]
      public init(before: [DrawingID], after: [DrawingID]) {
          self.before = before
          self.after = after
      }
  }
  ```
  - Make `drawingsDelta: DrawingsDelta?` optional.
  - Add `public let hiddenOriginalIdsDelta: HiddenIdsDelta?`.
  - Preserve exact nested default-delta parameter types with trailing defaults:
    `init(drawingsDelta: DrawingsDelta? = nil, hiddenOriginalIdsDelta: HiddenIdsDelta? = nil, isUndone: Bool = false, defaultDelta: DrawingDefaultStyleDelta? = nil, textDefaultDelta: DrawingTextDefaultStyleDelta? = nil)`.
- Enable `canUndoDrawing`, `canRedoDrawing`, `undoDrawing()`, `redoDrawing()` in `.review` mode on `TrainingEngine`:
  - `applyUndoEntry`:
    - If `drawingsDelta` is non-nil: applies insert/remove/replace to `reviewDrawings` (when `flow.mode == .review`) or `drawings` (otherwise).
    - If `hiddenOriginalIdsDelta` is non-nil (guarded `flow.mode == .review`): restores `loadedReviewHiddenIds = undo ? delta.before : delta.after`.
    - Replays `defaultDelta` / `textDefaultDelta` via existing `DrawingSession` handlers if non-nil.
    - Increments `reviewDrawingsRevision += 1` (in `.review`) or `drawingsRevision += 1` (otherwise).
- Update `DrawingEditRouter.undoDrawing` / `redoDrawing`:
  - Remove `flow.mode != .review` early guard.
  - Keep `defer { syncSelectionByState(...) }` (`U-G5`/`U-G6`/`U-G7`):
    - In `.review` mode, `syncSelectionByState` validates `selectedDrawingID` against both layers (`reviewDrawings` for `.review`; visible/revealed `drawings` for `.original`), clearing orphaned selection after delete/hide and restoring `.review` / `.original` selection consistency.
  - Bulk UI-only `[全部显示] / [全部隐藏]` NEVER calls `recordDrawingUndoDelta` or `recordReviewHiddenUndoDelta`, NEVER modifies `loadedReviewHiddenIds`, and NEVER clears `drawingUndoEntry`.

### D212 — Two-Layer Hit Testing (D40), Ghost Rendering (`0.30` Alpha + Loupe) & Hollow Gray Read-Only Nodes
- **Files**:
  - `ios/Contracts/Sources/KlineTrainerContracts/Render/RenderStateBuilder.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingHitTester.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/Render/KLineRenderState.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingNodeGeometry.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingNodeRenderer.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingLoupeGeometry.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/Render/KLineView+Drawing.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/Render/DrawingLoupeView.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/Render/ChartContainerView.swift`
- **Single-Pipeline Visibility & Layer-Aware Hit Testing (D40 Hit ≡ Render)**:
  - In `RenderStateBuilder`: add `static func visibleDrawingsWithLayers(engine: TrainingEngine, panel: PanelId, tick: Int, revealingHiddenOriginals: Bool = false) -> (entries: [(drawing: DrawingObject, layer: DrawingLayer)], ghostDrawingIDs: Set<DrawingID>)` applying ALL shared visibility gates (`belongsToPanel`, `revealTick <= tick`, `DrawingToolRegistry.tools` gate — intentionally excluding unreachable legacy `.ray`/`.time` tool types cleanly — and in `.review` mode `loadedReviewHiddenIds` filtering when `!revealingHiddenOriginals` vs collecting `ghostDrawingIDs` when `revealingHiddenOriginals == true`), **AND** applying both projection passes (`applyNodeDragOverride` + `applyTextEditProjection`, leaving read-only `.original` entries untouched and tagging any `.creating` preview as `.review` in review mode), emitting `.original` entries followed by `.review` entries (matching visual z-order). `RenderStateBuilder.visibleDrawings(...)` delegates to this same helper so render (`KLineRenderState`) and hit (`DrawingHitTester.firstHitLayered`) consume the exact same projected geometry without dropping live drag/text previews or diverging.
  - In `DrawingHitTester.swift`: keep `firstHit(in drawings: ...)` unchanged for single-layer callers, and add `firstHitLayered(in ordered: [(drawing: DrawingObject, layer: DrawingLayer)], ...)` consuming `RenderStateBuilder.visibleDrawingsWithLayers(...).entries` directly, reverse-scanning `ordered` (matching visual z-order: `.review` hit before `.original`), and returning `(drawing: DrawingObject, layer: DrawingLayer)?`.
- **Render State & Loupe Ghost Propagation (`0.30` Alpha)**:
  - Add `public let ghostDrawingIDs: Set<DrawingID>` (default `[]`) and `public let selectedDrawingIsReadOnly: Bool` (default `false`) to `KLineRenderState` (preserving `drawings: [DrawingObject]` and default initializer compatibility).
  - In `RenderStateBuilder.visibleDrawingsWithLayers` / `make`: populate `ghostDrawingIDs` and compute `selectedDrawingIsReadOnly = (engine.flow.mode == .review && session.selectedLayer == .original)`.
  - In `RenderStateBuilder.makeNodelessDragPreview`: look up `draggingID` in `engine.flow.mode == .review ? engine.reviewDrawings : engine.drawings` so `.cycle` / `.fib` nodeless drag previews work for review drawings.
  - In `DrawingLoupeGeometry.swift`:
    - Add `public let ghostDrawingIDs: Set<DrawingID>` (default `[]`) to `DrawingLoupeState` and its `init`.
    - Add `ghostDrawingIDs: Set<DrawingID> = []` parameter to both `DrawingLoupeLayout.buildState(...)` and `DrawingLoupeLayout.buildPendingPolylineState(...)`.
  - In `ChartContainerView.swift` (`:733–773` loupe call sites): pass `view.renderState.ghostDrawingIDs` into both `DrawingLoupeLayout.buildState` and `buildPendingPolylineState`.
  - In `KLineView+Drawing.swift`: add `ghostDrawingIDs: Set<DrawingID> = []` to `KLineView.drawDrawings(...)`; wrap any drawing whose `id` is in `ghostDrawingIDs` with `ctx.saveGState(); ctx.setAlpha(0.30); ... ctx.restoreGState()`.
  - Pass `renderState.ghostDrawingIDs` from `KLineView.draw(_:)` and `state.ghostDrawingIDs` from `DrawingLoupeView.swift` into `KLineView.drawDrawings(...)`.
- **Cross-Platform Hollow Gray Read-Only Selection Visual**:
  - In `DrawingNodeGeometry.swift` (actual `DrawingToolType` cases: `.horizontal`, `.trend`, `.channel`, `.polyline`, `.golden`, `.wave`, `.cycle`, `.fib`, `.timeRuler`, `.rect`, `.text`; `toolsWithoutNodes = [.cycle, .fib]`):
    - Add `readOnlyAnchorMarks(for drawing: DrawingObject, mapper: CoordinateMapper, isVisible: Bool, maxAnchors: Int) -> [NodeMark]`:
      - Guard `isVisible`.
      - For `.text`: project `drawing.anchors.first` (text box anchor, index `0`) plus `drawing.tailAnchor` (index `textTailNodeIndex`, also `0`) when `drawing.textForm != .plain`, so both `.plain` and boxed/callout `.text` originals display clear read-only rings (an intentional read-only visual exemption from D11's interactive-mark rule; `hitTestNode` never consumes `readOnlyAnchorMarks`).
      - For all other tools (including `.cycle` and `.fib`): project `drawing.anchors.prefix(max(0, maxAnchors))` via `projectAnchor(...)`.
      - Interactive `hitTestNode` continues calling `marks(for:)` strictly for writable drawings (never for `.original`).
  - In `DrawingNodeRenderer.swift` (pure CoreGraphics — NO UIKit, host `swift test` pixel-tested):
    - Add `public static let readOnlyRingRGBA = AppColorRGBA(red: 0x8E / 255.0, green: 0x8E / 255.0, blue: 0x93 / 255.0, alpha: 1.0)`.
    - Add `public static func drawReadOnly(ctx: CGContext, marks: [DrawingNodeGeometry.NodeMark], clipTo frame: CGRect, diameter: CGFloat = DrawingNodeGeometry.visualDiameter)` creating `CGColor(srgbRed:green:blue:alpha:)` from `readOnlyRingRGBA` and stroking `1.5pt` hollow ellipses (`.real`) and `1.5pt` hollow stroked proxy triangles (`.proxy`) with zero fill.
  - In `KLineView+Drawing.drawSelectionNodes`: when `state.selectedDrawingIsReadOnly`, compute `readOnlyAnchorMarks(...)` and draw `DrawingNodeRenderer.drawReadOnly(...)` instead of interactive solid nodes.

### D213 — `DrawingEditRouter` & `ChartContainerView` Layer Authorization
- **Files**: `DrawingEditRouter.swift`, `ChartContainerView.swift`
- **Permission Matrix in `.review` Mode**:
  | Operation / Control | `selectedLayer == nil` | `selectedLayer == .original` | `selectedLayer == .review` |
  |---|---|---|---|
  | Draw new / Polyline draft / New text | Allowed (commits to `.review`) | Allowed (draw mode creates in `.review`) | Allowed (commits to `.review`) |
  | Drag nodes (`captureNodeDragCandidate` / `committedDraggableDrawing`) | N/A | **Forbidden** | Allowed (if `!locked`) |
  | Text inline edit (`commitOrCancelTextEdit` / tap existing `.text`) | N/A | **Forbidden** (selects read-only only) | Allowed (if `!locked`) |
  | Type / Style (`[类型]` & `stylePanelWillBeVisible` / `updateDrawingStyle`) | Allowed (new defaults) | **Forbidden** (`typeEnabled = false`) | Allowed (if `!locked`) |
  | Lock / Unlock (`lockableIgnoringGeometry`) | Disabled | **Forbidden** | Allowed |
  | Delete (`deletableIgnoringGeometry`) | Disabled | **Forbidden** | Allowed (if `!locked`) |
  | Single-line Hide / Show (Key 6 tap) | Disabled | **Allowed** | Disabled |
  | Bulk Reveal / Hide (Key 6 long-press) | **Allowed** | **Allowed** | **Allowed** |
  | Undo / Redo | Allowed (per stack) | Allowed (per stack) | Allowed (per stack) |
- **Implementation Points**:
  - `DrawingEditRouter`:
    - Remove `flow.mode != .review` blocks in `editableIgnoringGeometry`, `activePolylineDraftSession`, `deletableIgnoringGeometry`, `commitOrCancelTextEdit`, `routeAndSelect`, `lockableIgnoringGeometry`, `handleSelectTap`, `undoDrawing`, `redoDrawing`.
    - Check `(engine.flow.mode == .review && session.selectedLayer == .original)` as strictly read-only (`editable/deletable/lockable/typePanelEnabled` return `false`), targeting `engine.reviewDrawings` in `.review` when `selectedLayer == .review`.
    - In `routeAndSelect` (`:634`): compute `wasPresent` against `engine.flow.mode == .review ? engine.reviewDrawings : engine.drawings` when lifting the D84 gate at `:644`.
    - `handleSelectTap` obtains `ordered` from `RenderStateBuilder.visibleDrawingsWithLayers(...)` (with `revealingHiddenOriginals`), calls `DrawingHitTester.firstHitLayered(in: ordered, ...)`, passes `.original` or `.review` to `session.setCommittedSelection(id:panel:layer:)`, and never calls `session.beginTextEditing(...)` for `.original` hits.
    - `syncSelectionByState` validates existence across `(reviewDrawings -> .review, visible/revealed drawings -> .original)` so selection remains consistent across delete/hide/undo/redo/mode transitions.
  - `ChartContainerView`:
    - `rebuildRenderState`: keep all `@Observable` reads BEFORE `guard bounds.width > 0` (**G5 Source Guard**!), including `drawingSession.selectedLayer`, `drawingSession.revealingHiddenOriginals`, `engine.reviewDrawingsRevision`, and `engine.loadedReviewHiddenIds`.
    - `handleDrawingTap`: lift `engine.flow.mode != .review` guards on `.draw` text creation and `.select` tap.
    - `committedDraggableDrawing`: read `engine.reviewDrawings` in `.review` mode and guard `drawingSession.selectedLayer != .original`.

### D214 — `ReviewNetChange` Length-Prefix Canonicalization & `clearArchive` Atomic Empty-Clear
- **Files**:
  - `ios/Contracts/Sources/KlineTrainerContracts/Persistence/ReviewArchiveRepository.swift`
  - `ios/Contracts/Sources/KlineTrainerPersistence/Internal/ReviewArchiveRepositoryImpl.swift`
  - `ios/Contracts/Sources/KlineTrainerPersistence/DefaultAppDB.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/PreviewFakes/InMemoryFakes.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator+Review.swift`
  - Test conformers: `SlowReviewArchiveRepo` (`ios/Contracts/Tests/KlineTrainerContractsTests/ReviewPersistenceTests.swift:97`) and `ThrowingMarkersArchiveProxy` (`ios/Contracts/Tests/KlineTrainerPersistenceTests/CoordinatorDiskEvictionRedlineTests.swift:803`)
- **`ReviewNetChange` Key Canonicalization**:
  - Replace separator-joined strings (`|`, `:`, `;`) in `ReviewNetChange` (`ReviewArchiveRepository.swift`) with length-prefixed `lp(_:)` encoding (same injective construction as `DrawingSignature.swift`), covering `id`, `toolType`, `anchors`, `style`, `locked`, `text`, `tailAnchor`, multiplicity counts, and canonical `hiddenOriginalIds`.
  - Eliminates separator collision bugs while preserving `hide-only` dirty detection (`workingHiddenIds != committedHiddenIds`).
- **Atomic Empty-Clear (`clearArchive`)**:
  - Add `func clearArchive(recordId: Int64) throws` to `ReviewArchiveRepository` protocol:
    - `ReviewArchiveRepositoryImpl`: executes `DELETE FROM review_archive WHERE record_id = ?` inside existing DB helper, atomically clearing both `saved_*`「已复盘」 and `working_*`「复盘中」.
    - `DefaultAppDB` (`DefaultAppDB.swift:12`): implements `clearArchive(recordId:)` forwarding to `ReviewArchiveRepositoryImpl.clearArchive(db:recordId:)`.
    - `InMemoryReviewArchiveRepository` (`InMemoryFakes.swift`), `SlowReviewArchiveRepo`, and `ThrowingMarkersArchiveProxy`: implement `clearArchive(recordId:)`.
- **`TrainingSessionCoordinator+Review.commitReview`**:
  - Evaluate strict forward-preserving empty criterion:
    ```swift
    let isStrictEmpty = engine.reviewDrawings.isEmpty
        && engine.loadedReviewHiddenIds.isEmpty
        && engine.loadedReviewLossy.unknownRaw.isEmpty
        && engine.loadedReviewUnknownTopLevel.isEmpty
    if isStrictEmpty {
        try reviewArchiveRepo.clearArchive(recordId: recordId)
        ... // sync baseline & marker to clean non-reviewed state
    } else {
        try reviewArchiveRepo.commitSaved(...) // atomically clears working_step_tick & working_drawings
    }
    ```
  - Guarantees §12.4 "删空清『已复盘』" while strictly preserving `hide-only` commits and archives containing `unknownRaw` or `unknownTopLevel`.
  - **Parent Reconciliation & Atomicity**: Note `clearArchive` (`DELETE FROM review_archive WHERE record_id = ?`) intentionally supersedes parent §12.4/D7's named `clearSaved` so both `saved_*` and `working_*` columns are cleared atomically at commit time; the `else` branch calls only `commitSaved` (no redundant `clearWorking` needed, as `commitSaved` atomically clears `working_step_tick=NULL, working_drawings=NULL`).
  - Call `drawingSession?.resetReviewRevealOverride()` on review lifecycle transitions (`review`, `resumePendingReview`, `backReview`, `endReviewSave`, `endReviewDiscard`, `abandonReview`).

### D215 — Unified `TrainingView` Shell, `DrawingBottomBar` Review Hide Key, & `ReviewBulkHideMenu`
- **Files**: `DrawingModeBar.swift`, `TrainingView.swift`
- **`DrawingBottomBar` Layout & Parameters (`DrawingModeBar.swift`)**:
  - Trading mode (`showsHideKey == false`): `[类型] [🔒] [🗑] [↩] [↪]  <Spacer>  [⚙]` (6 buttons, unchanged).
  - Review mode (`showsHideKey == true`): `[类型] [🔒] [🗑] [↩] [↪] [隐藏/显示]  <Spacer>  [⚙]` (7 buttons; Key 6 sits right after `↪`, before `Spacer` + `⚙`, preserving P4.1 `⚙` settings access).
  - Add parameters (defaulted for trading mode compatibility):
    - `var typeEnabled: Bool = true` (`false` when `selectedLayer == .original` so `.original` selection disables `[类型]`)
    - `var showsHideKey: Bool = false`
    - `var hideKeyShowsUnhide: Bool = false` (true when selected `.original` ID is already in `loadedReviewHiddenIds`)
    - `var hideTapEnabled: Bool = false` (true iff `.review` mode && `selectedLayer == .original`)
    - `var bulkHideMenuEnabled: Bool = false` (true whenever in `.review` drawing mode, regardless of selection)
    - `var onToggleHide: () -> Void = {}`
    - `var onRevealAllOriginals: () -> Void = {}`
    - `var onHideAllOriginals: () -> Void = {}`
  - **Key 6 UI & Gesture Isolation**:
    - Render label `hideKeyShowsUnhide ? "显示" : "隐藏"` with eye / eye.slash icon.
    - Gate short-tap action on `hideTapEnabled` with dimmed visual opacity when `!hideTapEnabled`.
    - **CRITICAL SwiftUI constraint**: Do NOT place `.disabled(!hideTapEnabled)` on the view hosting `.onLongPressGesture`; keep long-press active on a non-disabled container whenever `bulkHideMenuEnabled == true` so long-press opens `ReviewBulkHideMenu` (`[全部显示]`, `[全部隐藏]`) anytime in review drawing mode—even with nothing selected or a `.review` drawing selected.
    - Selecting `[全部显示]` sets `revealingHiddenOriginals = true` and dismisses menu; `[全部隐藏]` sets `revealingHiddenOriginals = false` and dismisses menu.
- **`TrainingView.swift` Unified Shell**:
  - Enable `画图` entry button in review mode alongside `ReviewControlBar` (leaving `topBar` & Track B indicator slots untouched).
  - Unify `showsFloatingDrawingTool`, `stylePanelWillBeVisible` (enabled in review mode whenever `isDrawingActive && typeRowExpanded && !isPolylineDraftActive && !isTextEditingActive && engine.drawingSession.selectedLayer != .original`), `DrawingBottomBar` / `PolylineDraftBottomBar` replacement while drawing in review, `DrawingSettingsPopover` + `DrawingSnapLoupeControlsView` (`DrawingSnapLoupeControlsView.swift:38–47`), and `DrawingTextInputBar` when editing `.review` text.
  - Exiting drawing mode in review restores `ReviewControlBar` without resetting `revealingHiddenOriginals` mid-session (it resets when leaving or re-entering review per §12 D17).

### D216 — Autosave Trigger via `reviewDrawingsRevision`
- **File**: `TrainingView.swift` (TrainingView body at `:535`, pinned by `TrainingViewShellSourceGuardTests.swift:157`)
- Replace `.onChange(of: engine.reviewDrawings.count)` on `TrainingView` body (`:535`) with `.onChange(of: engine.reviewDrawingsRevision)`:
  - Fires autosave (`coordinator.autosaveReview(engine:)`) for review drawing append, delete, style/lock/anchor/text edits, single-line hide/unhide, and review undo/redo.
  - Does NOT fire for UI-only `drawingSession.revealingHiddenOriginals` changes or temporary selection taps.

### D217 — Verification Matrix & Legacy Gate Transition
- **Unit & Integration Tests (`swift test` in `ios/Contracts`)**:
  - **Two-Layer Hit & Authorization**: overlapping `review` vs `original` prefers `review`; `original` selection allows Hide/Show only (blocks node drag, style edit, lock, delete, text edit, `[类型]`); `review` selection allows full edit/style/lock/delete/text/draw.
  - **Delete + Undo/Redo**: `deleteDrawing(id:)` in review removes review line + bumps `reviewDrawingsRevision` + supports undo/redo cleanly for ordinary tools and single-node/full polyline deletion; `removeReviewDrawing(at:)` removes and clears stack + bumps revision.
  - **D16 Cross-Layer ID Uniqueness**: `appendReviewDrawing` rejects any `id` matching an existing `original` drawing ID.
  - **Single-Line Hide/Show + Undo/Redo + Autosave**: hiding/unhiding `.original` updates `loadedReviewHiddenIds`, increments `reviewDrawingsRevision`, triggers autosave, enters single-step `DrawingUndoEntry`, and restores cleanly on undo/redo.
  - **UI-Only `[全部显示] / [全部隐藏]` (D17)**: unhides originals visually with `ghostDrawingIDs` (`0.30` alpha in main canvas AND `DrawingLoupeView`), enables hit-testing & single-line 「显示」 during reveal, leaves `loadedReviewHiddenIds`, `ReviewNetChange`, undo stack, and `reviewDrawingsRevision` unchanged, and resets to `false` on review re-entry/exit.
  - **Cross-Platform Read-Only Node Geometry & Rendering**: selected `.original` produces `selectedDrawingIsReadOnly == true`, `readOnlyAnchorMarks` covers both node tools, `toolsWithoutNodes` (`.cycle`, `.fib`), and `.text` (`.plain` + tail), and `DrawingNodeRenderer.drawReadOnly` passes host pixel assertions with `#8E8E93` `1.5pt` hollow strokes.
  - **Net Change & Atomic Empty-Clear**: `ReviewNetChange` collision resistance (`|`/`:`/`;` in IDs/text) + `hide-only` dirties `ReviewNetChange` and persists via `commitSaved` (NEVER cleared); strict empty (`reviewDrawings.isEmpty && loadedReviewHiddenIds.isEmpty && unknownRaw.isEmpty && unknownTopLevel.isEmpty`) calls `clearArchive` clearing both 「已复盘」 and 「复盘中」; presence of `unknownRaw` or `unknownTopLevel` preserves saved archive.
- **Complete Legacy Gate-Flip & Source-Guard Inventory**:
  - Update pre-P5 review-lockout assertions to verify P5 two-layer/read-only behavior:
    - `TrainingEngineDrawingSessionTests.swift` (preserve `L12` at `:1041` single `locked: newLocked` semantic write and `L12b` at `:1063` 16 `drawings` structural write sites; update review lockout expectations)
    - `DrawingEditRouterTests.swift` (D34/D84 review expectations -> P5 layer authorization)
    - `DrawingUndoStackTests.swift:411, :429` (N-O review undo lockout -> review undo/redo + hide/unhide undo)
    - `DrawingCommitRouteTests.swift:65` (D84 review commit block -> review commit to `reviewDrawings`)
    - `PolylineDraftRouterTests.swift:345` (D84 review draft block -> review polyline draft)
    - `ChartContainerViewDrawingSessionTests.swift:198–223` (D34 review tap/drag lockout -> P5 layer tap & `.original` drag block vs `.review` drag allow)
    - `Render/DrawingInteractionUISourceGuardTests.swift:70` (`reviewCannotReachSelectMode` -> unified review shell), `:110` (`bottomBarHasExactlyFiveKeys` -> re-baseline for 6 base buttons + optional review hide key), `:378, :389` (`G4b` `stylePanelWillBeVisible` exact expression enabling review while excluding `.original`)
    - `Drawing/DrawingSessionSourceGuardTests.swift:197–205` (`G5`: add `selectedLayer`, `revealingHiddenOriginals` to session needle list + pre-bounds checks for `reviewDrawingsRevision` & `loadedReviewHiddenIds`)
    - `Drawing/DrawingAutoSelectSourceGuardTests.swift`
    - `Render/TrainingViewShellSourceGuardTests.swift:157` (`.onChange(of: engine.reviewDrawingsRevision)`)
  - Keep `U-G1..U-G7` and `G1` source guards passing.
- **Required Verification Commands**:
  - `swift test --package-path ios/Contracts`
  - Mac Catalyst `xcodebuild test`
  - `bash .github/scripts/catalyst-gate.sh` & `bash .github/scripts/catalyst-gate.test.sh` (sync baseline if needed)
  - iOS app build (`xcodebuild build`)
  - `./scripts/quality-check.sh --swift`
