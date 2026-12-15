# WP-A4 Implementation Plan: 多周期跨屏联动十字光标（文华/TV 标准方案 A）

> **For agentic workers:** Follow `workflow-routing` (`W2 — Standard`), `review-routing` (`L2 — Deep`), `engineering-quality`, `verification-before-completion`, and `test-driven-development`.

**Goal:** Deliver `WP-A4` (formerly `P0-X`) as a single focused package upgrading the existing dual-pane mutually-exclusive crosshair to **multi-period cross-pane synced crosshair (WenHua/TV Scheme A)**:
1. **Pure Platform-Independent Time Alignment (`CrosshairTimeAlignment.swift`, `import Foundation` only):** Align `(sourcePeriod, sourceCandle, sourceIndex)` against `revealedTargetCandles` (`<= currentTick`, zero future leakage) across all 9 periods (`1m`, `3m`, `5m`, `15m`, `30m`, `60m`, `daily`, `weekly`, `monthly`), handling same-period, small→large, large→small (closing-bar snap `snappedIndex = lastIdx` + optional `highlightIndexRange = firstIdx...lastIdx` when `lastIdx > firstIdx`), and missing-history `nil` fallback.
2. **Cross-Pane Broadcast & Generalized Sync Shape (`CrosshairSyncBridge.swift`):** Panel-indexed broadcast state (`CrosshairSyncState(sourcePanel:sourcePeriod:sourceCandle:sourceIndex:)`) establishing the multi-pane broadcast architecture for WP-A5/A6 (`1×1~3×3` multi-pane grids; WP-A5 will migrate the panel identifier type when moving beyond 2-case `PanelId`).
3. **Cross-Pane Visual Sync (Scheme A, 4 Skins & Copy Sanitization Compatible):**
   - Primary panel retains full crosshair (horizontal + vertical lines, price/sub-chart reading label, time label, floating OHLC card).
   - Synced visible panel(s) render: (a) vertical line spanning main chart + all visible sub-charts (`frames.mainChart.minY ... frames.contentBottomY`), (b) bottom time label, (c) subtle vertical highlight band on large→small spans across main + all sub-charts, (d) synced real-time OHLC floating card (`cursorPrice: snapped.close`, colored vs `previousClose`, respecting sanitized closing-price semantics) + main/sub-chart indicator legend refresh, with all colors derived from `AppPalette` / `UIChartPalette` (zero hardcoded red/green or fixed light/dark colors) and full `CopySanitizationMode` support.
4. **Out-of-Bounds Gentle Auto-Scroll, Smooth Ownership Transfer & Clean Exit:**
   - Deduplicated per-candle (`snappedIndex` change) auto-scroll via `TrainingEngine.scrollPanelToRevealCandle(...)` entering `.freeScrolling` through `PanelStateReducer.reduce(.panStarted)` + `.offsetApplied`, clamped strictly to `[minOffset, maxOffset]` (`<= currentTick`), without moving the primary panel.
   - Pressing on the synced panel smoothly transfers primary control to that panel and demotes the old primary panel to synced; tapping anywhere, pressing Esc, entering drawing mode, switching single/dual mode, switching periods, or leaving the view cleanly clears all panels with zero residual artifacts.

**Baseline & Branch:** `origin/main @ 12f8c357` → `feat/wp-a4-cross-pane-synced-crosshair`

---

## Global Constraints & Explicit Non-Goals

- **Explicit Non-Goals (HARD RED LINES):**
  - ❌ NO iPad `1×1~3×3` multi-grid layout UI (`WP-A5`).
  - ❌ NO Scheme B (forcing physical X-pixel alignment by panning the other panel).
  - ❌ NEVER modify `backend/**`, `ios/Contracts/Sources/KlineTrainerContracts/Models/Models.swift`, `CONTRACT_VERSION`, or `docs/governance/m01-schema-versioning-contract.md`.
  - ❌ Track 2 (`WP-B2`/`WP-B3`) anti-collision rule: put ALL new unit/integration tests in **new standalone test files** (`CrosshairTimeAlignmentTests.swift`, `CrosshairSyncRenderTests.swift`, `CrosshairSyncIntegrationTests.swift`); NEVER modify `ModelsTests.swift`, `RenderStateBuilderTests.swift`, or any existing test file.
- **Platform, Compatibility & Quality:**
  - `IPHONEOS_DEPLOYMENT_TARGET = 17.6`, **0 compiler warnings** in `ios/Contracts/Sources/`.
  - Preserve `ChartContainerView.init(panel: PanelId, engine: TrainingEngine, crosshairOwner: Binding<PanelId?> = .constant(nil))` 2-arg/3-arg public source compatibility.
  - Preserve `RenderStateBuilder.make(...)` 8-parameter public signature unchanged (do NOT add a 9th parameter, which would trip SwiftLint `function_parameter_count` error threshold `8`). Use a compact 5-parameter internal entry `RenderStateBuilder.make(engine:panel:bounds:crosshairInput:options:)` that public `make(...)` forwards to.
  - Strictly zero future candle leakage (`<= currentTick`) and blind-test safety.
  - Keep SwiftLint clean (`file_length <= 500`, `type_body_length <= 350`, `function_body_length <= 60`, `cyclomatic_complexity <= 10`, `line_length <= 140`, `function_parameter_count <= 6` on all new functions, `large_tuple < 3`, zero `!` force unwraps).
  - Never chain extra `.onChange` modifiers onto `TrainingView.trainingContent` / `body` (Xcode 16 type-check timeout guard); hook into existing lifecycle handlers.

---

## Architecture & File Map

### New Production Files
1. `ios/Contracts/Sources/KlineTrainerContracts/Render/CrosshairTimeAlignment.swift` (`import Foundation` only)
2. `ios/Contracts/Sources/KlineTrainerContracts/Render/CrosshairAutoScrollPlanner.swift` (`import Foundation`, `import CoreGraphics`)
3. `ios/Contracts/Sources/KlineTrainerContracts/Render/CrosshairSyncBridge.swift` (`import Foundation`)

### Modified Production Files
1. `ios/Contracts/Sources/KlineTrainerContracts/Theme/Theme.swift` — semantic `syncedCrosshair*` tokens on `AppPalette` and cached `UIColor` properties on `UIChartPalette` (derived strictly from `text` and `background`, zero red/green).
2. `ios/Contracts/Sources/KlineTrainerContracts/Render/KLineRenderState.swift` — append `public let syncedCrosshair: SyncedCrosshairTarget?` (default `nil` in `init` so `.empty` and all existing callers stay source-compatible).
3. `ios/Contracts/Sources/KlineTrainerContracts/Render/CrosshairLayout.swift` — add `SyncedCrosshairResolved` and `CrosshairLayout.resolveSynced(...)`.
4. `ios/Contracts/Sources/KlineTrainerContracts/Render/RenderStateBuilder.swift` & `RenderStateBuilder+Indicators.swift` — add `CrosshairRenderInput` + `RenderBuildOptions` structs and 5-parameter internal `RenderStateBuilder.make(engine:panel:bounds:crosshairInput:options:)` (leaving 8-parameter public `make(...)` untouched and forwarding to it); feed `syncedCrosshair?.snappedIndex` into `resolveLegendFocusIndex(...)` when `crosshair == nil && !isPreview`.
5. `ios/Contracts/Sources/KlineTrainerContracts/Render/KLineView.swift` & `KLineView+Crosshair.swift` — resolve synced geometry at draw time (`CrosshairLayout.resolveSynced`); draw highlight band below candles (`drawSyncedCrosshairHighlightBand`); draw synced vertical line + bottom time label + synced OHLC card (`drawSyncedCrosshair`); trigger `setNeedsDisplay()` on `copySanitizationMode` change when `crosshairPoint != nil || syncedCrosshair != nil`.
6. `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingEngine.swift` — add `scrollPanelToRevealCandle(index:renderBounds:panel:)` using `CrosshairAutoScrollPlanner`, stopping panel deceleration if active, calling `reduce(.panStarted, on: panel)` to ensure `.freeScrolling`, and applying delta through `applyOffsetDelta(...)` without calling `propagateLinkage`.
7. `ios/Contracts/Sources/KlineTrainerContracts/Render/ChartContainerView.swift` — add internal `crosshairSyncBridge: CrosshairSyncBridge?` wiring (preserving public `init`), deduplicated publish on `snappedIndex` change, tick-advance sticky-crosshair re-publish via `DispatchQueue.main.async`, smooth primary↔synced ownership transfer, synced auto-scroll, forwarding `syncedCrosshair` in `rebuildRenderState` / `setCrosshair` / `setSyncedCrosshair` (keeping preview rasterizer `nil`), and clean lifecycle teardown.
8. `ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingView.swift` — hold `@State private var crosshairSyncBridge = CrosshairSyncBridge()`, pass into `ChartContainerView`, and call `clearAllCrosshairs()` inside existing `toggleDrawing()`, `.onChange(of: engine.paneMode)`, `.onChange(of: engine.periodStateRevision)`, `.onDisappear`, and `handleKeyboardShortcutAction(.dismissCrosshair)`.

### New Standalone Test Files
1. `ios/Contracts/Tests/KlineTrainerContractsTests/Render/CrosshairTimeAlignmentTests.swift`
2. `ios/Contracts/Tests/KlineTrainerContractsTests/Render/CrosshairSyncRenderTests.swift`
3. `ios/Contracts/Tests/KlineTrainerContractsTests/Render/CrosshairSyncIntegrationTests.swift`

---

## Detailed Design Invariants

### 1. Time Alignment Semantics (`CrosshairTimeAlignment.swift`)
Reuses `TrainingSetPeriodSemantics.shanghaiCalendar`, `isCloseLabelled`, and `periodEnd`:
- Period granularity order: `.m1 < .m3 < .m5 < .m15 < .m30 < .m60 < .daily < .weekly < .monthly`.
- Private `struct TimeBounds: Equatable, Sendable { let lower: Int64; let upper: Int64; let lowerInclusive: Bool }` (avoids 3-tuple SwiftLint `large_tuple` warning):
  - Opening-side calendar periods (`.daily`, `.weekly`, `.monthly`):
    - `upper = TrainingSetPeriodSemantics.periodEnd(datetime: datetime, period: period)` (`23:59:59` Asia/Shanghai).
    - `lower` (using explicit weekday arithmetic in `shanghaiCalendar`, NEVER `.weekOfYear` interval APIs because `shanghaiCalendar.firstWeekday` defaults to Sunday):
      - `.daily` → `shanghaiCalendar.startOfDay(for: date)`
      - `.weekly` → `pyWeekday = (shanghaiCalendar.component(.weekday, from: dayStart) + 5) % 7`; `shanghaiCalendar.date(byAdding: .day, value: -pyWeekday, to: dayStart)` (Monday `00:00:00`)
      - `.monthly` → 1st day of `(year, month)` `00:00:00` in `shanghaiCalendar`
    - `lowerInclusive = true` (`[lower, upper]`).
  - Close-labelled intraday periods (`.m1/.m3/.m5/.m15/.m30/.m60`):
    - `upper = datetime`, `lower = datetime - durationSeconds(period)`, `lowerInclusive = false` (`(lower, upper]`).
- **Same period:** binary search exact `datetime`; return `SyncedCrosshairTarget(snappedIndex: idx, highlightIndexRange: nil)` or `nil`.
- **Small → Large:** binary search first candle with `periodEnd >= sourceCandle.datetime`; verify `sourceCandle.datetime` falls inside that candle's `TimeBounds` (and for close-labelled targets with `idx > startIndex`, `sourceCandle.datetime > candles[idx - 1].datetime`); return `SyncedCrosshairTarget(snappedIndex: idx, highlightIndexRange: nil)` or `nil`.
- **Large → Small:** compute source candle's `TimeBounds`; binary search `firstIdx` and `afterLastIdx` in `revealedTargetCandles`; if `firstIdx < afterLastIdx`, `lastIdx = afterLastIdx - 1`, `highlightIndexRange = (lastIdx > firstIdx) ? (firstIdx...lastIdx) : nil`, `snappedIndex = lastIdx`; else `nil`.
- **Zero Future Leakage Derivation at Call Sites:** Always derive `revealedTargetCandles` via `let atomic = TrainingSetPeriodSemantics.resolveAtomicCandles(in: engine.allCandles)?.candles; guard let currentIdx = RenderStateBuilder.effectiveCurrentCandleIndex(candles: allTarget, tick: engine.tick.globalTickIndex, atomic: atomic)` and pass `allTarget[0...currentIdx]`.

### 2. Gentle Auto-Scroll (`CrosshairAutoScrollPlanner.swift`)
- Guard `0 <= targetIndex <= currentIdx` (`effectiveCurrentCandleIndex`) — **zero future leakage**.
- Compute safe margin `min(max(2, visibleCount / 10), max(0, (visibleCount - 1) / 3))` (`0` when `visibleCount <= 2`), collapsing `safeLeft` to `0` at `visibleStart == 0` and `safeRight` to `currentIdx` at `visibleEnd >= currentIdx`.
- When `targetIndex` is already inside `[safeLeft, safeRight]`, return `nil`.
- Otherwise compute centered `desiredStartIndex = targetIndex - targetVisible / 2`, map to `desiredWholeShift = min(max(core.baseStartIndex - desiredStartIndex, 0), core.upperBound)`, convert via `RenderStateBuilder.roundTripEdge`, clamp to `[ob.minOffset, ob.maxOffset]`, and return `nil` if `abs(clampedOffset - panelState.offset) <= 1e-4`.
- `TrainingEngine.scrollPanelToRevealCandle(...)` guards `!drawingSession.drawingModeActive` and calls `reduce(.panStarted, on: panel)` (guaranteeing `interactionMode == .freeScrolling` post-condition from `.autoTracking` while `.drawing` is unreachable by construction) and `applyOffsetDelta(delta, panel: panel)` without calling `propagateLinkage`.

### 3. Coordinator Lifecycle, Draw-Time Resolution & Ownership Transfer (`ChartContainerView.swift`)
- `moveCrosshair` broadcasts to `crosshairSyncBridge` ONLY when `idx != lastSnappedIndex` (120Hz zero-redundant-work guarantee).
- On tick advance or viewport change while `crosshairActive` is true on primary panel, `rebuildRenderState` checks whether the re-snapped `(sourcePeriod, sourceCandle, sourceIndex)` changed under the parked crosshair point; if changed, it schedules `DispatchQueue.main.async` to re-publish the updated `CrosshairSyncState` to `crosshairSyncBridge` (never mutating another panel synchronously during SwiftUI `updateUIView`).
- Every `exitCrosshair(releaseOwnership: true)` path clears both `crosshairPoint` and `syncedCrosshairTarget`, calls `crosshairSyncBridge?.clear()`, and clears `crosshairOwner`.
- When secondary panel receives long-press (`enterCrosshair`):
  - Sets `crosshairOwner = panel` and broadcasts new `CrosshairSyncState`.
  - Old primary panel's `applySyncedCrosshair` demotes `crosshairActive = false` / `arbiter.crosshairMode = false` / `crosshairPoint = nil` and sets `syncedCrosshairTarget = aligned`.
  - Old primary panel's `sync(...)` observes `CrosshairTapResolver.resolveSyncExit` returning `.exitTakenOver` and demotes primary flags **without** wiping `syncedCrosshairTarget`.
- Every live render-state build path in `Coordinator` (`rebuildRenderState`, `setCrosshair`, `setSyncedCrosshair`) forwards `syncedCrosshair: crosshairPoint == nil ? syncedCrosshairTarget : nil` via the 5-param internal `RenderStateBuilder.make(engine:panel:bounds:crosshairInput:options:)`.

---

## Verification Matrix
1. `swift test --package-path ios/Contracts` (0 warnings in `Sources/`, 100% pass).
2. `./scripts/quality-check.sh --incremental --swift --base origin/main --enforce-mode lint` (`blocking=0`).
3. `git diff --name-only origin/main` confirms zero edits to `backend/**`, `Models.swift`, `CONTRACT_VERSION`, `m01-schema-versioning-contract.md`, `ModelsTests.swift`, `RenderStateBuilderTests.swift`, or any pre-existing test file.
4. Mac Catalyst full `xcodebuild test` + sync `.github/scripts/catalyst-total-baseline.txt`, `catalyst-uikit-baseline.txt`, `catalyst-gate.test.sh` & fixtures + `bash .github/scripts/catalyst-gate.test.sh` + `bash .github/scripts/catalyst-gate.sh <log>` (`GATE PASS`, 0 warnings).
5. Concrete iPhone Simulator + concrete iPad Simulator `xcodebuild build` (exit 0).
6. L2 Independent Pre-PR Review (`omp_review`) + non-programmer Chinese physical-device acceptance checklist in PR.

---

## L2 Plan Review Ledger

```text
Review: Plan / feat/wp-a4-cross-pane-synced-crosshair (Round 1 -> Round 2)
Tier: L2
Reviewer requested: omp_review / opencode-go / glm-5.3 / high (read-only: read,grep,glob)
Runtime observed: opencode-go / glm-5.3, exit=0, stderr=0B, tools=['glob','grep','read']
Outcome: CHANGES_REQUIRED (R1) -> PASS (R2)
Rounds: 2 / 3 / 6
Failed invocations: 0
Fallback / escalation: none
Budget extensions: none
Unresolved blockers: none
```

- **Round 1 (`CHANGES_REQUIRED` — `opencode-go / glm-5.3 / high`, exit=0):**
  - Closed Major #1 (`RenderStateBuilder.make` 9th param would trip SwiftLint `function_parameter_count` error threshold `8` — preserved 8-param public `make(...)` and added 5-param internal `make(engine:panel:bounds:crosshairInput:options:)` with `CrosshairRenderInput` + `RenderBuildOptions`), Minor #2–#8 (`.panStarted` transition, `exitCrosshair` bridge clear, tick-advance sticky re-publish, draw-time resolution & rebuild call sites, `revealedTargetCandles` derivation `allTarget[0...currentIdx]`, explicit Python-weekday arithmetic for weekly lower bound, `cursorPrice: snapped.close`), and Suggestions #9–#10 (`TimeBounds` struct, WP-A5 `PanelId` migration clarification).
- **Round 2 (`PASS` — `opencode-go / glm-5.3 / high`, exit=0):**
  - Verified all Round 1 closures against actual source files and `.swiftlint.yml`. 0 Critical, 0 Major, 0 Minor remaining. Ready for implementation.

---

## L2 Pre-PR Review Ledger

```text
Review: Pre-PR / 12f8c357..e570e7da (Round 1 -> Round 4)
Tier: L2
Reviewer requested: R1 attempt 1: omp_review / opencode-go / glm-5.3 / high; R1 fallback, R2, R3 & R4: omp_review / kimi-code / k3.1-pro / high (read-only: read,grep,glob)
Runtime observed: R1 kimi-code / k3.1-pro (exit=0, stopReason=stop, tools=['glob','grep','read'], commit afb6f772); R2 kimi-code / k3.1-pro (exit=0, stopReason=stop, tools=['glob','grep','read'], commit 349633b2); R3 kimi-code / k3.1-pro (exit=0, stopReason=stop, tools=['grep','read'], commit 06eb9aa3); R4 kimi-code / k3.1-pro (exit=0, stopReason=stop, stderr=0B, tools=['glob','grep','read'], commit e570e7da)
Reason: Cross-module UIKit/SwiftUI crosshair state, 9-period time alignment, zero-future-leakage invariant, skin/sanitization parity, complexity refactoring, portrait↔landscape rotation & right-overhang sync fix, and branch-wide Pre-PR readiness
Outcome: CHANGES_REQUIRED (R1) -> PASS (R2) -> PASS (R3) -> PASS (R4)
Rounds: 4 / 4 / 6
Failed invocations: 1 (R1 attempt 1: opencode-go / glm-5.3 HTTP 402 quota limit used up)
Fallback / escalation: R1 fallback from opencode_go to kimi_code (kimi_k31_pro_high) per review-routing L2 candidate order; R2, R3 & R4 reused kimi_k31_pro_high for corrective/post-fix re-reviews
Budget extensions: Round 4 authorized (4/4/6) — user reported intermittent missing small-pane synced crosshair on iPhone portrait -> landscape -> portrait rotation; fixed in e570e7da with +9 regression tests & full verification, followed by targeted Round 4 re-review by kimi_k31_pro_high
Unresolved blockers: none
```

- **Round 1 (`CHANGES_REQUIRED` — `kimi-code / k3.1-pro / high` @ `afb6f772`):**
  - **Major (`TrainingView.swift:622-630`; `ChartContainerView.swift:475,780-834`):** `.onChange(of: engine.paneMode)` only called `clearAllCrosshairs()` when `newMode != .dual`, allowing a single-pane crosshair to survive `single -> dual` and republish via `scheduleStickyCrosshairRepublishIfNeeded`.
  - **Closure (`349633b2`):** Updated `TrainingView.swift` to call `clearAllCrosshairs()` unconditionally on every `paneMode` transition, updated `ChartContainerView.Coordinator.reconcileCrosshairLifecycleInSync` with `lastSyncedPaneMode` change detection before `rebuildRenderState`, and expanded `WP-A4-3 cleanup` in `CrosshairSyncIntegrationTests.swift` to cover both `dual -> single` and `single -> dual` teardown.
- **Round 2 (`PASS` — `kimi-code / k3.1-pro / high` @ `349633b2`):**
  - Confirmed Round 1 Major closure, stale republish prevention, regression test effectiveness, and zero blocking findings across re-verified builds/tests/gates.
- **Round 3 (`PASS` — `kimi-code / k3.1-pro / high` @ `06eb9aa3`):**
  - Verified behavior-preserving complexity/duplication refactoring (`RenderStateBuilder+DrawingAssembly.swift`, `ChartContainerView+CrosshairSync.swift`, `CrosshairAutoScrollPlanner.swift`, `CrosshairLayout.swift`, and the 3 test files): preserved `@MainActor` isolation, access control, `<= currentIdx` zero-future-leakage invariant, unconditional `paneMode` teardown, and full test/gate/Simulator passes (`blocking=0`, 0 new complexity/duplication advisories).
- **Round 4 (`PASS` — `kimi-code / k3.1-pro / high` @ `e570e7da`):**
  - Verified rotation & right-overhang synced-crosshair bugfix (`CrosshairAutoScrollPlanner.isPixelVisible`, `CrosshairLayout.clampedInteractivePoint`, `CrosshairSyncBridge.publish(_:force:)`, `ChartContainerView` + `ChartContainerView+CrosshairSync` bounds-change sticky clamping / async synced-target re-reveal / late-registration active state replay, and `TrainingView` `clearAllCrosshairs()` on single-pane period switches) plus all 9 new regression tests (`WP-A4-host-1`..`5` and `WP-A4-12`..`15`), Catalyst 2988/365 (`260` UIKit), host `2729/332`, `quality-check` `blocking=0`, and iPhone/iPad Simulator builds.
  - Non-blocking **Minor** recorded: `WP-A4-12` (`CrosshairSyncIntegrationTests.swift:369-426`) falls back cleanly in windowless Catalyst when `KLineView` subviews aren't materialized, and chart-bearing rotation branches only assert non-nil state; non-blocking because `WP-A4-14` independently tests resize reveal, primary clamping, `CrosshairLayout.resolveSynced`, and manual-pan stability, while physical-device rotation remains in the PR manual checklist.
