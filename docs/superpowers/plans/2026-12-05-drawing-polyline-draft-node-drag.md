# 轨道 A · A1：折线草稿画制中直接拖动已有节点调整 实施计划

> **For agentic workers:** Follow Superpowers TDD (`test-driven-development`) & `engineering-quality`. Complete each task Red -> Green cleanly before moving to the next.

**Goal**: Enable direct dragging of any already-placed anchor node during polyline draft mode (`isPolylineDraftActive == true`, including single-anchor drafts) with live segment preview, P4/P4.1 loupe + OHLC snap integration (preserving D134d/D137 invariants), isolated `PolylineDraftStep` (`.append`/`.move`) draft undo/redo history, and concentric focus ring `◎` synchronization.
**Spec**: `docs/superpowers/specs/2026-12-05-drawing-polyline-draft-node-drag-design.md` (Rev 3, L2 Spec Review PASSED)
**Branch**: `feat/drawing-polyline-draft-node-drag` (based on `origin/main` `94bcc643`)

---

## Strict Isolation Boundaries (HARD RED LINES)

- **Track B (B1) FORBIDDEN**: NEVER edit `Geometry.swift`, `RenderStateBuilder.swift`'s `geometryCore` / `offsetBounds` / `makeViewport` / horizontal `CoordinateMapper` logic, or `KLineView+AxisGrid.swift`, `KLineView+Candles.swift`, `KLineView+Volume.swift`, `KLineView+MACD.swift`.
- **Track C / Shared Contract FORBIDDEN**: NEVER edit `backend/**`, `Home*`, `Settings*`, `Analytics*`, `Settlement*`, `Models.swift`, `CONTRACT_VERSION`, or add SQLite migrations.

---

## File Map

### Modified Production Files (`ios/Contracts/Sources/KlineTrainerContracts/`)
1. `Drawing/DrawingSession.swift` — `PolylineDraftStep`, `pendingDraftUndoStack`, `pendingDraftRedoStack`, computed `pendingRedoAnchors`, `canUndoPolylineDraftStep`, `canRedoPolylineDraftStep`, `polylineDraftFocusedNodeIndex`, `polylineDraftPreviewID`, `NodeDragMode.polylineDraftAnchor`, `NodeDragPayload.polylineDraft(original:current:)`, `nodeDragCurrent`, internal mutators (`addAnchor` `.polyline` gate, `commitPolylineDraftNodeMove`, `focusPolylineDraftNode`, `undoPendingAnchor`, `redoPendingAnchor`, `discardPendingAnchors`, `commitPending` draft-stack clear).
2. `Drawing/DrawingPendingGeometry.swift` — `hitTestNode(anchors:point:mapper:hitRadius:)` reusing `elements(anchors:mapper:).marks` + `DrawingNodeGeometry.nearestNode`.
3. `Drawing/DrawingNodeDrag.swift` — DRY anchor-space cores (`clampPrice`, `clampIndex`, `draggedAnchorCore`, `resolveSingleAnchorCore`), exhaustive `case .polylineDraftAnchor: return nil` in `computePayload` & `resolvePayload`, plus `producesRealPendingNode`, `draggedPendingAnchor`, and `resolvePendingPayload`.
4. `Render/KLineRenderState.swift` — `public let pendingSelectedNodeIndex: Int? = nil`.
5. `Render/RenderStateBuilder.swift` — Apply live `.polylineDraftAnchor` override in `visiblePendingAnchors`, compute `pendingSelectedNodeIndex`, add `case .polylineDraft: return d` in `applyNodeDragOverride` (maintaining G10; strict Track B isolation).
6. `Render/KLineView.swift` & `Render/KLineView+Drawing.swift` — Extract shared `drawPendingElements(...)` helper; add `selectedNodeIndex: Int? = nil` parameter to `drawPendingDrawing(...)` with fallback `pendingAnchors.isEmpty ? nil : pendingAnchors.count - 1` (preserving `DrawDrawingsDispatchTests:341,538`); pass `renderState.pendingSelectedNodeIndex` in `KLineView.draw(_:)`.
7. `Drawing/DrawingLoupeGeometry.swift` — Add defaulted `pendingAnchors: [DrawingAnchor]? = nil`, `pendingStyle: DrawingDefaultStyle? = nil` on `DrawingLoupeState`; add `DrawingLoupeLayout.buildPendingPolylineState(...)`; handle `case .polylineDraft: return d` in `applyPayload`.
8. `Render/DrawingLoupeView.swift` — Render `state.pendingAnchors` + `state.pendingStyle` segments, nodes, `◎` (`selectedNodeIndex: state.draggingNodeIndex`), and `reticleCenter` locked to dragged pending `.real` mark.
9. `Drawing/DrawingEditRouter.swift` — Keep `nodeDragPreconditions` UNTOUCHED (G4); add `polylineDraftNodeDragPreconditions` and `handlePolylineDraftNodeTapIfHit`; update `canUndoPolylineAnchor` / `canRedoPolylineAnchor` to read `!nodeDragInFlight && session.canUndoPolylineDraftStep` / `canRedoPolylineDraftStep` (keeping G14 exact set equality).
10. `Render/ChartContainerView.swift` — Add `case readyPending` to `NodeDragLookup`, branch in `activeNodeDrag()` for `.polylineDraftAnchor` (G11), tap interception in `handleDrawingTap` strictly after `guard !DrawingEditRouter.nodeDragInFlight` (line 444), draft candidate capture/accept preserving G2/G3①/G8/G9, `resolveBeganNodeDrag` helper keeping `.began` at exact 2 `nodeDragCandidate = nil` clears (G8 = 4 total), `.changed` & `.ended, .cancelled` using `finalizeAndCommit(..., commitDraftMove:)` (`.cancelled` and `finalizeNodeDragInPlace` pass `false`, never writing sentinel ID to `engine.drawings`).

### Modified / New Test Files (`ios/Contracts/Tests/KlineTrainerContractsTests/`)
1. `Drawing/DrawingPendingGeometryTests.swift` — Single-anchor & multi-anchor `hitTestNode` tests (`.real`, `.proxy`, `hitRadius=11`, tie-break).
2. `Drawing/DrawingNodeDragGeometryTests.swift` & `Drawing/DrawingDragSnapTests.swift` — D134d/D137 pending clamping + P4.1 1.5pt deadzone & OHLC snap + confirm no `.horizontal` `grabPoint.x` fork.
3. `Drawing/PolylineDraftRouterTests.swift` (or new `Drawing/PolylineDraftNodeDragTests.swift`) — Mixed `.append`/`.move` undo/redo, zero-net-change & `.cancelled` preserving redo stack, undo to 0 anchors preserving Q4, tap-existing-node switching `◎` without duplicate point, single-anchor finish blocked (`>= 2`), finish commits 1 `DrawingsDelta` isolating draft steps, `discardPendingAnchors` cleanup & G13 guard.
4. `Render/DrawingLoupeIntegrationTests.swift` & `Render/NodeDragRenderOverrideTests.swift` & `Drawing/DrawDrawingsDispatchTests.swift` — Render preview zero-write, `pendingSelectedNodeIndex` default-newest regression pin, loupe single/multi pending state & reticle focus, `KLineView+Drawing` focused ring bitmap test.
5. `Drawing/DrawingSessionSourceGuardTests.swift` & `ChartEngine/NodeDragSourceGuardTests.swift` & `Render/ChartContainerDraftNodeDragTests.swift` — Update `DrawingSession` mutator list & G5 `polylineDraftFocusedNodeIndex` check, update G13 expected `endNodeDrag()` call count `2 -> 3` with conditional-discard assertion, and test Coordinator candidate/drag/tap/cancel end-to-end (gated `#if canImport(UIKit)` on Catalyst where Coordinator lives).

---

## Tasks

### Task 1: `DrawingSession`草稿步骤历史栈、聚焦索引与 `.polylineDraftAnchor` 状态契约（TDD）

- **Files**:
  - Test: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/PolylineDraftNodeDragTests.swift` (create)
  - Guard sync: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingSessionSourceGuardTests.swift`, `ChartEngine/NodeDragSourceGuardTests.swift` (G13)
  - Modify: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingSession.swift`
- **Steps**:
  1. Write failing tests in `PolylineDraftNodeDragTests.swift` covering:
     - `addAnchor` with `.polyline` pushes `.append` and focuses newest index; non-`.polyline` `addAnchor` does NOT push draft step.
     - `commitPolylineDraftNodeMove(index:to:)`: updates anchor & focus ring, pushes `.move`, clears redo; no-op when `newAnchor == oldAnchor` (neither pushes `.move` nor clears redo).
     - `undoPendingAnchor()` / `redoPendingAnchor()`: `.append` verifies `pendingAnchors.last == anchor` BEFORE mutating; `.move` restores `from`/`to` & sets focus index to `index` (out-of-range `.move` pops & returns `false`); undoing back to 0 anchors retains `isPolylineDraftActive == true` & `pendingAnchorPanel`.
     - `pendingRedoAnchors` projects `.append` anchors; `canUndoPolylineDraftStep`/`canRedoPolylineDraftStep` reflect step stacks.
     - `discardPendingAnchors()` clears draft stacks, focus index, and calls `endNodeDrag()` **only** when `nodeDragOwner?.mode == .polylineDraftAnchor` (leaves non-draft owners untouched); `commitPending` clears draft stacks and focus index when committing.
     - `focusPolylineDraftNode(at:)`: updates `polylineDraftFocusedNodeIndex` when `isPolylineDraftActive == true` and index is valid (or `nil`); fails closed (no-op) when `!isPolylineDraftActive` or index out-of-range.
     - `nodeDragCurrent` returns `current` for `.polylineDraft(original:current:)`; `polylineDraftPreviewID == "__polyline_draft_preview__"`.
  2. Run `cd ios/Contracts && swift test --filter PolylineDraftNodeDragTests` — verify compile/test failure (Red).
  3. Implement D203 in `DrawingSession.swift` strictly keeping all mutators `internal` (no new `public func`) and `nodeDragOwner =` only in `beginNodeDrag`/`endNodeDrag` (G15 = 2). At the same time, add fail-closed placeholder arms in all remaining exhaustive switches across the codebase so both host and Catalyst targets remain cleanly compilable at Task 1 boundary:
     - Host-compiled switches: `DrawingNodeDrag.computePayload` & `resolvePayload` (`case .polylineDraftAnchor: return nil`), `RenderStateBuilder.applyNodeDragOverride` (`case .polylineDraft: return d`), `DrawingLoupeLayout.applyPayload` (`case .polylineDraft: return d`).
     - UIKit/Catalyst-only switch: `ChartContainerView.finalizeAndCommit` (`case .polylineDraft: break`).
  4. Sync `DrawingSessionSourceGuardTests` (add `commitPolylineDraftNodeMove(`, `focusPolylineDraftNode(` to mutator list) and `NodeDragSourceGuardTests` G13 (`2 -> 3` + `.polylineDraftAnchor` condition check).
  5. Run `swift test --filter "PolylineDraftNodeDragTests|DrawingSessionSourceGuardTests|NodeDragSourceGuardTests|PolylineDraftRouterTests"` — verify PASS (Green).

### Task 2: `DrawingPendingGeometry.hitTestNode` 统一草稿节点命中（TDD）

- **Files**:
  - Test: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingPendingGeometryTests.swift`
  - Modify: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingPendingGeometry.swift`
- **Steps**:
  1. Write failing tests in `DrawingPendingGeometryTests`:
     - Single `.real` anchor hit within `hitRadius = 11pt` returns `0`; miss at `> 11pt` returns `nil`.
     - `.proxy` offscreen anchor is NOT hittable (`nil`).
     - Multi-anchor overlapping radius picks deterministic nearest node (tie-break smaller index).
  2. Run `swift test --filter DrawingPendingGeometryTests` — verify failure (Red).
  3. Implement `DrawingPendingGeometry.hitTestNode(anchors:point:mapper:hitRadius:)` delegating directly to `elements(anchors: anchors, mapper: mapper).marks` + `DrawingNodeGeometry.nearestNode(to: point, among: marks, radius: hitRadius)`.
  4. Run `swift test --filter DrawingPendingGeometryTests` — verify PASS (Green).

### Task 3: `DrawingNodeDrag` 共享核心抽离、D134d/D137 草稿夹取与 P4.1 吸附（TDD）

- **Files**:
  - Test: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingNodeDragGeometryTests.swift`, `Drawing/DrawingDragSnapTests.swift`
  - Modify: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/DrawingNodeDrag.swift`
- **Steps**:
  1. Write failing tests:
     - `producesRealPendingNode` for visible vs off-viewport anchors (single & multi anchor).
     - `draggedPendingAnchor`: zero translation identity, horizontal-only preserves price, out-of-bounds clamps to pixel-rounded `.real` edge (`clampPrice` + `clampIndex` idempotency, D137).
     - `resolvePendingPayload`: P4.1 1.5pt vertical deadzone suppresses snap & yields `snapMatch == nil`; larger vertical move with `snapEnabled == true` snaps to candle OHLC and sets `payload == .polylineDraft(original: base, current: finalAnchor)` + continuous `loupeFocus`; does NOT use any `.horizontal` `grabPoint.x` fork (`focalCandleIndex` tracks candle center + translation).
  2. Run `swift test --filter "DrawingNodeDragGeometryTests|DrawingDragSnapTests"` — verify failure (Red).
  3. Refactor `DrawingNodeDrag.swift` cleanly per D205:
     - Down-parameterize `clampPrice(_:mapper:)`.
     - Parameterize `clampIndex(_:mapper:producesReal:)`, `draggedAnchorCore(...)`, and `resolveSingleAnchorCore(...)` so both `DrawingObject`-based callers (`draggedAnchor`, `resolveSingleAnchor`) and bare `[DrawingAnchor]` callers (`draggedPendingAnchor`, `resolvePendingPayload`) execute the single shared math & snap core without duplication.
     - Keep `case .polylineDraftAnchor: return nil` in `computePayload` & `resolvePayload`.
  4. Run `swift test --filter "DrawingNodeDragGeometryTests|DrawingDragSnapTests|DrawingNodeDragSessionTests"` — verify PASS (Green).

### Task 4: 渲染状态预览、`pendingSelectedNodeIndex` 与主图 `◎` 绘制（TDD）

- **Files**:
  - Test: `ios/Contracts/Tests/KlineTrainerContractsTests/Render/NodeDragRenderOverrideTests.swift` (Host), `Drawing/DrawDrawingsDispatchTests.swift` (UIKit-gated `#if canImport(UIKit)` — Catalyst), `Drawing/VisibleDrawingsAnchorIdentityGuardTests.swift` (optional commentary)
  - Modify: `Render/KLineRenderState.swift`, `Render/RenderStateBuilder.swift`, `Render/KLineView.swift`, `Render/KLineView+Drawing.swift`
- **Steps**:
  1. Write failing tests:
     - Host (`NodeDragRenderOverrideTests.swift`): during active `.polylineDraftAnchor` drag with `.polylineDraft(_, current)`, `renderState.pendingAnchors[idx]` reflects `current` while `drawingSession.pendingAnchors[idx]` stays unmodified (zero write) and `renderState.pendingSelectedNodeIndex == idx`; after drag ends & `focusPolylineDraftNode(at: 0)` on a 3-anchor draft, `renderState.pendingSelectedNodeIndex == 0`; adding a 4th anchor shifts `pendingSelectedNodeIndex == 3`.
     - Catalyst/UIKit (`DrawDrawingsDispatchTests.swift`, inside `#if canImport(UIKit)`): `KLineView.drawPendingDrawing(..., selectedNodeIndex: 0)` on `[a0, a1]` draws concentric ring `◎` around `a0` instead of `a1`; direct calls without `selectedNodeIndex:` preserve existing `:341,538` last-anchor behavior.
  2. Verify Red:
     - Host: `cd ios/Contracts && swift test --filter NodeDragRenderOverrideTests` (must fail before impl).
     - Catalyst UIKit: `cd ios/Contracts && xcodebuild test -scheme KlineTrainerContracts-Package -destination 'platform=macOS,variant=Mac Catalyst' -only-testing:KlineTrainerContractsTests/DrawDrawingsDispatchTests -derivedDataPath /tmp/derived` (must fail on new bitmap test before impl).
  3. Implement D206 strictly outside Track B sections of `RenderStateBuilder.swift` (ONLY touch `visiblePendingAnchors`, `pendingSelectedNodeIndex` in `make`, and `applyNodeDragOverride`'s `.polylineDraft` arm):
     - Add `pendingSelectedNodeIndex: Int? = nil` on `KLineRenderState`.
     - Extract `drawPendingElements(...)` in `KLineView+Drawing.swift` (`#if canImport(UIKit)` matching file guard) and update `drawPendingDrawing(..., selectedNodeIndex: Int? = nil)` + `KLineView.draw(_:)` call site.
  4. Verify Green:
     - Host: `cd ios/Contracts && swift test --filter "NodeDragRenderOverrideTests|VisibleDrawingsAnchorIdentityGuardTests"`
     - Catalyst UIKit: `cd ios/Contracts && xcodebuild test -scheme KlineTrainerContracts-Package -destination 'platform=macOS,variant=Mac Catalyst' -only-testing:KlineTrainerContractsTests/DrawDrawingsDispatchTests -derivedDataPath /tmp/derived`

### Task 5: P4/P4.1 局部放大镜联动（单锚 & 多锚草稿实时预览）（TDD）

- **Files**:
  - Test: `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/DrawingLoupeGeometryTests.swift` (Host), `Render/DrawingLoupeIntegrationTests.swift` (UIKit-gated `#if canImport(UIKit)` — Catalyst)
  - Modify: `Drawing/DrawingLoupeGeometry.swift`, `Render/DrawingLoupeView.swift`
- **Steps**:
  1. Write failing tests:
     - Host (`DrawingLoupeGeometryTests.swift`): `DrawingLoupeLayout.buildPendingPolylineState` builds valid `DrawingLoupeState` for 1-anchor draft and 3-anchor draft dragging middle node: `pendingAnchors` contains live `current`, `draggingNodeIndex == anchorIndex`, `focalCandleIndex == resolved.loupeFocus.focalCandleIndex`, and `reticleCenter` locks to dragged `.real` pending node in zoomed bounds.
     - Catalyst/UIKit (`DrawingLoupeIntegrationTests.swift`, inside `#if canImport(UIKit)`): `DrawingLoupeCanvasView` renders pending polyline segments + focused ring when `state.pendingAnchors != nil` (reuse `KLineView.drawPendingElements` — zero duplicated drawing logic!).
  2. Verify Red:
     - Host: `cd ios/Contracts && swift test --filter DrawingLoupeGeometryTests`
     - Catalyst UIKit: `cd ios/Contracts && xcodebuild test -scheme KlineTrainerContracts-Package -destination 'platform=macOS,variant=Mac Catalyst' -only-testing:KlineTrainerContractsTests/DrawingLoupeIntegrationTests -derivedDataPath /tmp/derived`
  3. Implement D207 in `DrawingLoupeGeometry.swift` and `DrawingLoupeView.swift`.
  4. Verify Green: re-run both Host (`DrawingLoupeGeometryTests`) and Catalyst UIKit (`DrawingLoupeIntegrationTests`) commands above.

### Task 6: `DrawingEditRouter` & `ChartContainerView` 完整手势协同与全结构门禁收口（TDD）

- **Files**:
  - Test: `ios/Contracts/Tests/KlineTrainerContractsTests/Render/ChartContainerDraftNodeDragTests.swift` (create, `#if canImport(UIKit)` covering Catalyst) + `Drawing/PolylineDraftNodeDragTests.swift` (Router checks)
  - Modify: `Drawing/DrawingEditRouter.swift`, `Render/ChartContainerView.swift`, `Drawing/DrawingSessionSourceGuardTests.swift`
- **Steps**:
  1. Write failing Router & Coordinator integration tests:
     - Router: `polylineDraftNodeDragPreconditions` enforces non-review (D34/P5), `!nodeDragInFlight`, `isPolylineDraftActive`, panel match, `!pendingAnchors.isEmpty`; `handlePolylineDraftNodeTapIfHit` switches `polylineDraftFocusedNodeIndex` without adding anchor (host-runnable!).
     - Router: `canUndoPolylineAnchor` / `canRedoPolylineAnchor` respond to `.move` steps and lock `!nodeDragInFlight`; `finishPolylineDraft()` clears draft stacks and writes 1 `.add(Polyline)` to main undo stack.
     - Coordinator (`#if canImport(UIKit)`): single-anchor draft & multi-anchor draft drag lifecycle (`captureNodeDragCandidate` -> `acceptNodeDragCandidate` -> `.began` -> `.changed` -> `.ended`), outside-hit pan fallback, tap-without-drag swaps `◎` cleanly, `.cancelled` (D138) & `finalizeNodeDragInPlace` rollback without pushing `.move` or calling `engine.updateDrawingAnchor` with preview sentinel ID, period switch resets safely.
  2. Verify Red:
     - Host: `cd ios/Contracts && swift test --filter "PolylineDraftNodeDragTests|DrawingEditRouter"`
     - Catalyst UIKit (`ChartContainerDraftNodeDragTests.swift` wrapped in `#if canImport(UIKit)`): `cd ios/Contracts && xcodebuild test -scheme KlineTrainerContracts-Package -destination 'platform=macOS,variant=Mac Catalyst' -only-testing:KlineTrainerContractsTests/ChartContainerDraftNodeDragTests -derivedDataPath /tmp/derived`
  3. Implement D208 in `DrawingEditRouter.swift` & `ChartContainerView.swift`:
     - Keep `nodeDragPreconditions` verbatim (G4) & G14 sets exact.
     - Read `polylineDraftFocusedNodeIndex` in `rebuildRenderState` BEFORE `guard bounds.width > 0` and sync `DrawingSessionSourceGuardTests`.
     - Put `handlePolylineDraftNodeTapIfHit` in `.draw` strictly after `guard !DrawingEditRouter.nodeDragInFlight(engine: engine)` (line 444).
     - Implement `resolveBeganNodeDrag` helper so `.began` retains exact 2 `nodeDragCandidate = nil` clears (G8 total = 4).
     - Wire `.readyPending` in `NodeDragLookup`/`activeNodeDrag()` (G11) and `finalizeAndCommit(..., commitDraftMove:)` (`.ended` commits `.move` if net delta non-zero; `.cancelled`/`finalizeNodeDragInPlace` pass `commitDraftMove: false` and never call `engine.updateDrawingAnchor`).
  4. Verify Green:
     - Host: `cd ios/Contracts && swift test`
     - Catalyst UIKit: re-run `-only-testing:KlineTrainerContractsTests/ChartContainerDraftNodeDragTests` to confirm PASS.

### Task 7: 基线同步、全量门禁验证 & Independent L2 Pre-PR Review

- Run in exact order:
  1. `cd ios/Contracts && swift test`
  2. Regenerate Catalyst UIKit baseline (`catalyst-gate.test.sh` F1 + `catalyst-gate.sh` G8 require signed-in baseline to match all `#if canImport(UIKit)` tests including new ones in `DrawDrawingsDispatchTests`, `DrawingLoupeIntegrationTests`, `ChartContainerDraftNodeDragTests`):
     `python3 .github/scripts/uikit-expected-tests.py > .github/scripts/catalyst-uikit-baseline.txt`
  3. `bash .github/scripts/catalyst-gate.test.sh`
  4. Run canonical Mac Catalyst test (per `.github/workflows/catalyst-build.yml`, producing `.xcresult` for G8 & `.log` for G2–G7):
     `rm -rf /tmp/catalyst.xcresult /tmp/catalyst-build.log && (cd ios/Contracts && set -o pipefail && xcodebuild test -scheme KlineTrainerContracts-Package -destination 'platform=macOS,variant=Mac Catalyst' -only-testing:KlineTrainerContractsTests -derivedDataPath /tmp/derived -resultBundlePath /tmp/catalyst.xcresult 2>&1 | tee /tmp/catalyst-build.log)`
  5. Sync `.github/scripts/catalyst-total-baseline.txt` with observed `Test run with <N> tests ... passed` count if outside `[TOTAL_BASELINE - 30, TOTAL_BASELINE + 30]` (document baseline update in PR), then run Catalyst gate with log argument:
     `bash .github/scripts/catalyst-gate.sh /tmp/catalyst-build.log`
  6. Run canonical iOS App Build (per `.github/workflows/app-build.yml`):
     `rm -f /tmp/app-build.log && set -o pipefail && xcodebuild build -project ios/KlineTrainer/KlineTrainer.xcodeproj -scheme KlineTrainer -destination 'generic/platform=iOS Simulator' -derivedDataPath /tmp/app-derived CODE_SIGNING_ALLOWED=NO 2>&1 | tee /tmp/app-build.log`
     and verify `** BUILD SUCCEEDED **` with zero `error:` lines.
  7. `./scripts/quality-check.sh --swift`
  8. Verify `git diff --stat` confirms ZERO edits to Track B / Track C / forbidden files, clean up `/tmp/catalyst.xcresult` / `/tmp/catalyst-build.log` / `/tmp/app-build.log`, run Independent L2 Pre-PR Review via `omp` (`Review Routing V1.7.1`) and obtain `VERDICT: PASS`.
