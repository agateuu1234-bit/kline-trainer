# WP-A5 Durable State (`wp-a5-ipad-multigrid-core`)

## 1. Metadata & Provenance
- **Task ID**: `wp-a5-ipad-multigrid-core`
- **Package**: `WP-A5` (`D2b-1`: iPad Multi-Grid `1×1~3×3` Layout Core, Active Red Border & Dynamic Per-Cell Sub-Chart Capacity)
- **Branch**: `feat/wp-a5-ipad-multigrid-core`
- **Base Commit (`origin/main`)**: `1bf67157` (includes PR #293 `WP-A4` and PR #294 `WP-B3`, `CONTRACT_VERSION = "1.23"`)
- **Workflow Level**: `W3 — Full` (`workflow-routing` V1.1.1)
- **Review Tier**: `L2 — Deep` (`review-routing` V1.8.2; 3 soft / 6 hard default, user-authorized +2 extension to max 8 rounds for Pre-PR gate)
- **Current Stage**: `pr_updated_ready_for_device_retest`
- **Post-Device Bugfix Head Commit**: `3a6bbb175697e0c0d0b32b83e3f7081d92ce1a59` (`3a6bbb17`)
- **Authoritative Spec**: `docs/superpowers/specs/2026-12-15-wp-a5-ipad-multigrid-core-design.md` (v5 — `PASS` R5)
- **Authoritative Plan**: `docs/superpowers/plans/2026-12-15-wp-a5-ipad-multigrid-core.md` (v2 — `PASS` R2)

## 2. Requirements & Strict Scope Boundaries (`WP-A5` / `D2b-1`)
- **In Scope**:
  1. Independent iPad portrait/landscape multi-grid configuration across the 7 legal templates (`1×1`, `1×2`, `2×1`, `2×2`, `2×3`, `3×2`, `3×3`, max 9 cells; **strictly NO `2×4` or `3×4`**) with lossless fallback for legacy configs and zero impact on iPhone.
  2. Generalize `PanelId`, `PaneDisplayMode`, `SessionPeriodPaneState`, and `TrainingEngine` from 2 slots to 1–9 panels, keeping `.upper`/`.lower` source compatibility and lossless legacy pending/replay decoding; active red-border cell determines trade/hold/observe/step execution period; tap cell / bottom switcher / keyboard `1`–`9` switches active cell; `CrosshairSyncBridge` syncs across all visible cells per WP-A4 Plan A; drawing mode entry/exit and crosshair remain crash-free with zero ghost lines.
  3. Extend `SubChartCapacityPolicy` so each cell's sub-chart slot limit (0–4) degrades dynamically by live cell height, protecting main K-line readability on 3-row grids (`3×2`/`3×3`) across 2017 iPad Pro (10.5"/12.9", iPadOS 17.6/17.7), iPad mini 7, and Split View.
  4. Automatic graceful fallback when enabled/available period count `N < rows * cols` (including legacy v2 6-period sets), and automatic Split View narrow-window degradation to standard dual/single pane via `AdaptiveLayoutPolicy`.
  5. Open iPad-only portrait/landscape multi-grid template pickers and period-allocation preview in global `SettingsPeriodPaneView` and in-session `TrainingPeriodQuickSheet` (iPhone UI unchanged).
- **Explicit Non-Goals (Hard Boundaries)**:
  - **NO** `2×4` or `3×4` templates.
  - **NO** single-cell top-strip tap to temporarily zoom `1×1` and restore (`WP-A6` `D2b-2`; preserve existing 2-pane single/dual toggle with zero regression).
  - **NO** 9-pane deep dirty-rect frame-rate overhaul or complex cross-cell drawing shield redesign (`WP-A6` `D2b-2`).
  - **NO** edits to `backend/**`, `CONTRACT_VERSION`, `docs/governance/m01-schema-versioning-contract.md`, `ModelsTests.swift`, or `RenderStateBuilderTests.swift` (zero-conflict boundary with Track 2 `WP-B4`).
  - **NO** unguarded iOS 18+ APIs (`IPHONEOS_DEPLOYMENT_TARGET = 17.6`); **0** compiler warnings in `ios/Contracts/Sources/`.

## 3. Progress & Work Package Checklist
- [x] `git fetch origin main` & create branch `feat/wp-a5-ipad-multigrid-core` off `origin/main` (`1bf67157`)
- [x] Create durable state file `docs/superpowers/state/wp-a5-ipad-multigrid-core-state.md`
- [x] Write formal Design Spec & pass L2 Spec Review (`PASS` on R5)
- [x] Write Implementation Plan & pass L2 Plan Review (`PASS` on R2)
- [x] Implement multi-grid models, persistence, adaptive layout & sub-chart capacity policy
- [x] Generalize `TrainingEngine` & coordinators for 1–9 panels
- [x] Update render, crosshair sync, drawing safety, `TrainingView`, `SettingsPeriodPaneView`, and `TrainingPeriodQuickSheet`
- [x] Add independent unit/UIKit test suites & pass `swift test`, Catalyst gate (0 warnings), Simulator builds, and `quality-check`
- [x] Pass L2 Pre-PR Review & open PR with non-programmer Chinese real-device checklist

## 4. Independent Review Ledgers (L2 — Deep)

### 4.1 Spec Review
- Status: `PASS` (Round 5 closed cleanly; target `docs/superpowers/specs/2026-12-15-wp-a5-ipad-multigrid-core-design.md` v5)
- Round 1:
  - Review: Spec Review v1 (`docs/superpowers/specs/2026-12-15-wp-a5-ipad-multigrid-core-design.md`)
  - Tier: `L2 — Deep`
  - Reviewer requested: `omp / kimi-code / k3.1-pro / high` (fallback after `opencode-go / glm-5.3` HTTP 402 quota exhaustion)
  - Runtime observed: `providers={'kimi-code'}`, `models={'k3.1-pro'}`, `tools=['grep','read']`, exit 0, 5m38s
  - Reason: Initial WP-A5 architecture & multi-module invariants spec review
  - Outcome: `CHANGES_REQUIRED`
  - Rounds: `1 / 3 / 6`
  - Failed invocations: `1` (`opencode-go/glm-5.3` HTTP 402: OpenCode Go limit used up)
  - Fallback / escalation: Pool fallback `opencode-go` -> `kimi-code`
  - Budget extensions: `none`
  - Unresolved blockers: 7 Major + 1 Minor (fixed in Spec v2)
- Round 2:
  - Review: Spec Review v2 (corrective re-review)
  - Tier: `L2 — Deep`
  - Reviewer requested: `omp / kimi-code / k3.1-pro / high`
  - Runtime observed: `providers={'kimi-code'}`, `models={'k3.1-pro'}`, `tools=['grep','read']` (71 calls), exit 0, 8m24s, `stopReason='stop'`
  - Outcome: `CHANGES_REQUIRED`
  - Rounds: `2 / 3 / 6`
  - Failed invocations: `0`
  - Fallback / escalation: `none` (reused eligible `kimi-code`)
  - Budget extensions: `none`
  - Unresolved blockers: R1 #1/#3/#4/#5/#8 closed; 3 Major (Split View manual dual/single toggle preservation, holdOrObserve vs stepReviewForward contract split, N-cell shield consumers & slotIndex) + 1 Minor + 1 Suggestion (fixed in Spec v3)
- Round 3:
  - Review: Spec Review v3 (corrective re-review)
  - Tier: `L2 — Deep`
  - Reviewer requested: `omp / kimi-code / k3.1-pro / high`
  - Runtime observed: `providers={'kimi-code'}`, `models={'k3.1-pro'}`, `tools=['grep','read']` (28 calls), exit 0, 3m7s, `stopReason='stop'`
  - Outcome: `CHANGES_REQUIRED`
  - Rounds: `3 / 3 / 6`
  - Failed invocations: `0`
  - Fallback / escalation: `none`
  - Budget extensions (`review-routing` §4 — Round 4 authorized): R3 verified R2 Major 1, Major 2, Minor & Suggestion closed and confirmed no WP-A6/WP-B4 conflicts, leaving 1 crisp newly-surfaced defect: text-input shield ambiguity (`isTextInputShieldActive` + `nil` + `.hold`). Repair: replace with explicit `textInputShieldStates: [Int: PanelShield]` tri-state (`.pending` / `.rect` / `.unshielded`) + `.pendingAll` on missing geometry in Spec v4; reuse `kimi-code/k3.1-pro` high for Round 4 (`3 / 4 / 6`, 2 hard rounds remaining).
  - Unresolved blockers: R3 Major (text-input shield state machine -> resolved in Spec v4)
- Round 4:
  - Review: Spec Review v4 (targeted re-review of R3 blocker)
  - Tier: `L2 — Deep`
  - Reviewer requested: `omp / kimi-code / k3.1-pro / high`
  - Runtime observed: `providers={'kimi-code'}`, `models={'k3.1-pro'}`, `tools=['grep','read']` (27 calls), exit 0, 2m44s, `stopReason='stop'`
  - Outcome: `CHANGES_REQUIRED`
  - Rounds: `4 / 4 / 6`
  - Failed invocations: `0`
  - Fallback / escalation: `none` (capability-escalation assessment before penultimate Round 5: NOT warranted — no technical ambiguity, dispute, or diagnostic stagnation; 2 crisp deterministic 2-line spec fixes)
  - Budget extensions (`review-routing` §4 — Round 5 authorized): R4 confirmed `.multiGrid` tri-state design is coherent, leaving 2 concrete items: (1) legacy `.hold` in `.single`/`.dual` still returned early without writing `.pending`, and (2) `DrawingTapHitShieldTests.swift:154-156,186-188` asserts literal `session.shield[` in `ChartContainerView.swift` while §3 had not permitted updating that guard file. Repair: mandate `setTextInputShieldPending(panels: visiblePanels)` on legacy `.hold` + authorize contract-preserving guard update in `DrawingTapHitShieldTests.swift` in Spec v5; reuse `kimi-code/k3.1-pro` high for Round 5 (`4 / 5 / 6`, 1 hard round remaining).
  - Unresolved blockers: R4 Major 1 (legacy `.hold` transition) + Major 2 (`DrawingTapHitShieldTests.swift` guard permission) -> resolved in Spec v5
- Round 5:
  - Review: Spec Review v5 (targeted re-review of R4 items)
  - Tier: `L2 — Deep`
  - Reviewer requested: `omp / kimi-code / k3.1-pro / high`
  - Runtime observed: `providers={'kimi-code'}`, `models={'k3.1-pro'}`, `tools=['grep','read']` (13 calls), exit 0, 50s, `stopReason='stop'`
  - Outcome: `PASS`
  - Rounds: `5 / 5 / 6`
  - Failed invocations: `0`
  - Fallback / escalation: `none`
  - Budget extensions: Round 4 & Round 5 previously authorized (`review-routing` §4); gate closed cleanly at 5/6
  - Unresolved blockers: `none` (0 Critical, 0 Major, 0 Minor, 0 Suggestion)

### 4.2 Plan Review
- Status: `PASS` (Round 2 closed cleanly; target `docs/superpowers/plans/2026-12-15-wp-a5-ipad-multigrid-core.md` v2)
- Round 1:
  - Review: Plan Review v1 (`docs/superpowers/plans/2026-12-15-wp-a5-ipad-multigrid-core.md`)
  - Tier: `L2 — Deep`
  - Reviewer requested: `omp / opencode-go / glm-5.3 / high` -> fallback `omp / kimi-code / k3.1-pro / high`
  - Runtime observed: `providers={'kimi-code'}`, `models={'k3.1-pro'}`, `tools=['grep','read']` (46 calls), exit 0, 5m34s, `stopReason='stop'`
  - Outcome: `CHANGES_REQUIRED`
  - Rounds: `1 / 3 / 6`
  - Failed invocations: `1` (`opencode-go/glm-5.3` HTTP 402: OpenCode Go limit used up)
  - Fallback / escalation: Fresh L2 pool selection fallback `opencode-go` -> `kimi-code`
  - Budget extensions: `none`
  - Unresolved blockers: 3 Major (resolver decision table & fields, `reconcileVisiblePanels` production call sites + shrink test, host-pure + UIKit Split View manual-toggle verification) + 2 Minor (Task 5 file creation wording, numeric main-chart height oracle) -> fixed in Plan v2
- Round 2:
  - Review: Plan Review v2 (corrective re-review)
  - Tier: `L2 — Deep`
  - Reviewer requested: `omp / kimi-code / k3.1-pro / high`
  - Runtime observed: `providers={'kimi-code'}`, `models={'k3.1-pro'}`, `tools=['grep','read']` (21 calls), exit 0, 4m8s, `stopReason='stop'`
  - Outcome: `PASS`
  - Rounds: `2 / 3 / 6`
  - Failed invocations: `0`
  - Fallback / escalation: `none`
  - Budget extensions: `none`
  - Unresolved blockers: `none` (0 Critical, 0 Major, 0 Minor)

### 4.3 Pre-PR Review
- Status: `PASS` (Round 8 closed cleanly; reviewed code HEAD `ccdc354bc1de0c51012b70915d3e0a57fb6df27f`)
- Round 1 (`167c3613`):
  - Review: Pre-PR Review R1 (`1bf67157..167c3613`)
  - Tier: `L2 — Deep`
  - Reviewer requested: `omp / opencode-go / glm-5.3 / high` -> fallback `omp / kimi-code / k3.1-pro / high`
  - Runtime observed: `providers=['kimi-code']`, `models=['k3.1-pro']`, 140 read-only tool calls, `stopReason='stop'`
  - Outcome: `CHANGES_REQUIRED`
  - Rounds: `1 / 3 / 6`
  - Failed invocations: `1` (`opencode-go/glm-5.3` HTTP 402 limit used up)
  - Fallback / escalation: Pool fallback `opencode-go` -> `kimi-code`
  - Budget extensions: `none`
  - Unresolved blockers: Missing multi-grid crosshair publish & edge fixes (fixed in `a2d177e2`)
- Round 2 (`a2d177e2`):
  - Review: Pre-PR Review R2 (`1bf67157..a2d177e2`)
  - Tier: `L2 — Deep`
  - Reviewer requested: `omp / kimi-code / k3.1-pro / high` -> fallback `omp / openai-codex / gpt-6.2-sol / medium`
  - Runtime observed: `providers=['openai-codex']`, `models=['gpt-6.2-sol']`, 42 read-only tool calls, `stopReason='stop'`
  - Outcome: `CHANGES_REQUIRED` (2 Major, 1 Minor)
  - Rounds: `2 / 3 / 6`
  - Failed invocations: `1` (`kimi-code/k3.1-pro` HTTP 429 5-hour quota exceeded)
  - Fallback / escalation: Pool fallback `kimi-code` -> `openai-codex`
  - Budget extensions: `none`
  - Unresolved blockers: Rotation inherit layout decision, active period preservation across resize, UI hierarchy test coverage (fixed in `4358a281`)
- Round 3 (`4358a281`):
  - Review: Pre-PR Review R3 (`1bf67157..4358a281`)
  - Tier: `L2 — Deep`
  - Reviewer requested / observed: `openai-codex / gpt-6.2-sol / medium`, 54 read-only tool calls, `stopReason='stop'`
  - Outcome: `CHANGES_REQUIRED`
  - Rounds: `3 / 3 / 6`
  - Failed invocations / Fallback: `0` / `none` (reused `openai-codex`)
  - Budget extensions: `none`
  - Unresolved blockers: Explicit `1×1` still allowed return-to-dual toggle (fixed in `5e19ff30`)
- Round 4 (`5e19ff30`):
  - Review: Pre-PR Review R4 (`1bf67157..5e19ff30`)
  - Tier: `L2 — Deep`
  - Reviewer requested / observed: `openai-codex / gpt-6.2-sol / medium`, 43 read-only tool calls, `stopReason='stop'`
  - Outcome: `CHANGES_REQUIRED`
  - Rounds: `4 / 4 / 6`
  - Failed invocations / Fallback: `0` / `none`
  - Budget extensions (`review-routing` §4): Extended +1 (`4 / 4 / 6`) to verify explicit `1×1` return-to-dual UI & positive-control tests (`bd166f78`)
  - Unresolved blockers: Explicit `1×1` return-to-dual UI affordance verification gap (added in `bd166f78`)
- Round 5 (`bd166f78`):
  - Review: Pre-PR Review R5 (`1bf67157..bd166f78`)
  - Tier: `L2 — Deep`
  - Reviewer requested / observed: `openai-codex / gpt-6.2-sol / medium`, 80 read-only tool calls, `stopReason='stop'`
  - Outcome: `CHANGES_REQUIRED`
  - Rounds: `5 / 5 / 6`
  - Failed invocations / Fallback: `0` / `none`
  - Budget extensions (`review-routing` §4): Extended +1 (`5 / 5 / 6`) -> then +1 (`6 / 6 / 6`) to run live iPad Simulator XCUITest acceptance on `iPad Pro 13-inch (M5)`
  - Unresolved blockers: Required live iPad Simulator interactive run (caught & fixed 3 real iPadOS keyboard/menu issues in `9e7869ed`)
- Round 6 (`9e7869ed`):
  - Review: Pre-PR Review R6 (`1bf67157..9e7869ed`)
  - Tier: `L2 — Deep`
  - Reviewer requested / observed: `openai-codex / gpt-6.2-sol / medium`, 35 read-only tool calls, `stopReason='stop'`
  - Outcome: `CHANGES_REQUIRED` (closed R5 live finding; 1 newly surfaced High defect)
  - Rounds: `6 / 6 / 6` (default hard cap reached -> escalated to user; user approved Option A: fix + one-time +2 extension up to 8 total rounds)
  - Failed invocations / Fallback: `0` / `none`
  - Unresolved blockers: `TrainingKeyboardShortcutBridge.swift` only registered `UIKeyCommand`s `"1"`–`"2"`, omitting `"3"`–`"9"` (fixed + UIKit tests in `4770cf59`)
- Round 7 (`4770cf59`):
  - Review: Pre-PR Review R7 (`1bf67157..4770cf59`)
  - Tier: `L2 — Deep`
  - Reviewer requested / observed: `openai-codex / gpt-6.2-sol / medium`, 41 read-only tool calls, `stopReason='stop'`
  - Outcome: `INSUFFICIENT` (0 Critical/Major code defects in `4770cf59`)
  - Rounds: `7 / 8 / 8` (user-authorized +2 extension)
  - Failed invocations / Fallback: `0` / `none`
  - Unresolved items: Requested verbatim `9e7869ed..HEAD` diff + `1bf67157..HEAD` file manifest + live mounted-app hardware-key trace (`unfocused` -> `focused TextField` -> `post-blur`). Live `XCUIElement.typeKey` trace caught a real post-blur first-responder recovery bug in `TrainingKeyboardShortcutBridge.swift`, fixed + regression-tested in `ccdc354b`
- Round 8 (`ccdc354bc1de0c51012b70915d3e0a57fb6df27f`):
  - Review: Pre-PR Review R8 (`1bf67157..ccdc354bc1de0c51012b70915d3e0a57fb6df27f`, corrective final verification)
  - Tier: `L2 — Deep`
  - Reviewer requested / observed: `openai-codex / gpt-6.2-sol / medium`, 28 read-only tool calls (`grep`, `read`), `stopReason='stop'`
  - Outcome: **`PASS`** (`VERDICT: PASS — Round 8/8, ccdc354b. No Critical or Major findings in the corrective scope.`)
  - Rounds: `8 / 8 / 8`
  - Failed invocations / Fallback: `0` / `none`
  - Unresolved blockers: `none`

### 4.4 Post-PR Real-Device Bugfix Review (`PR #296`, `db1bf24b..3a6bbb17`)
- Status: `PASS` (Round 2 closed cleanly; reviewed commit `3a6bbb17`)
- Scope:
  1. Dark-mode gray haze behind transparent multi-grid `KLineView` cells (`MultiGridChartContainer.swift`: `GeometryReader` explicit per-cell frame + sibling `1pt` divider strips instead of `.background(dividerColor)` behind `VStack`/`HStack`).
  2. iPad portrait top/bottom bar horizontal overflow & unequal per-row column widths (`TrainingLayoutMetrics.swift`: pad/desktop `isWideTopBar` threshold `>= 960` and `.zero` -> `false`; `TrainingView.swift`: `Color.clear` + `.background` + `.overlay` root layout + wrapping/truncating `stockNameDisplay`).
  3. Resuming an unfinished session ("继续训练") adopts updated Homepage Settings (`periodPaneConfig` / `multiGridLayoutConfig`), while preserving in-session quick-sheet customization (`SessionPeriodState.swift`, `TrainingEngine.swift`, Coordinator call sites, `TrainingPeriodQuickSheet.swift`).
- Verification Evidence (executed after final edit `3a6bbb17`):
  - Host SwiftPM (`swift test --package-path ios/Contracts --disable-sandbox`): `2759 tests in 335 suites` + `KlineTrainerPersistenceTests` passed (`0` failures).
  - Cold Mac Catalyst (`xcodebuild test` `macOS,variant=Mac Catalyst`): `3026 tests in 369 suites` passed (`0` warnings in `ios/Contracts/Sources/`).
  - Catalyst Gate: `catalyst-gate.test.sh` `58/58` pass (`UIKit` baseline `268`), `catalyst-gate.sh` `GATE PASS` (`3026`).
  - Quality Check: `scripts/quality-check.sh --incremental --swift --base origin/main --enforce-mode lint` -> `blocking=0`.
  - iOS/iPadOS Simulator Universal Build (`generic/platform=iOS Simulator`): both `KlineTrainerContracts-Package` and `KlineTrainer.xcodeproj` `** BUILD SUCCEEDED **` with `0` warnings in `ios/Contracts/Sources/` (note: local CoreSimulator daemon version mismatch `1174.21.0` vs Xcode `1215.3.0` prevents named Simulator boot via `simctl`).
- Round 1 (`12cf76de`):
  - Review: Focused L2 Review R1 (`db1bf24b..12cf76de`)
  - Tier: `L2 — Deep`
  - Reviewer requested: `omp / opencode-go / glm-5.3 / high` -> fallback `omp / kimi-code / k3.1-pro / high`
  - Runtime observed: `providers=['kimi-code']`, `models=['k3.1-pro']`, 78 read-only tool calls (`grep`, `read`), exit 0, 5m16s, `stopReason='stop'`
  - Outcome: `CHANGES_REQUIRED` (`0 Critical, 2 Major, 0 Minor`)
  - Failed invocations / Fallback: `1` (`opencode-go/glm-5.3` HTTP 402 limit used up -> fallback to `kimi-code/k3.1-pro`)
  - Findings fixed in `3a6bbb17`: (1) explicit `1×1` / natural 2-cell -> homepage `.default` reset missed when `saved.paneMode` wasn't `.multiGrid`; (2) simultaneous homepage grid + period change could overwrite customized in-session period order.
- Round 2 (`3a6bbb17`):
  - Review: Focused L2 Corrective Review R2 (`12cf76de..3a6bbb17`)
  - Tier: `L2 — Deep`
  - Reviewer requested / observed: `kimi-code / k3.1-pro / high`, 6 read-only tool calls (`grep`, `read`), exit 0, 53s, `stopReason='stop'`
  - Outcome: **`PASS`** (`VERDICT: PASS` — both R1 Majors verified resolved, regression tests verified substantive, 0 Critical/Major/Minor)
  - Failed invocations / Fallback: `0` / `none`

## 5. WP-A6 Carry-Over Decisions (User-Confirmed)
The following 3 enhancements were explicitly deferred out of `WP-A5` (`PR #296`) and confirmed by the user for **`WP-A6` (`D2b-2`)**:
1. **Per-Cell Temporary `1×1` Zoom & Restore**: Every cell in multi-grid supports tapping to temporarily zoom into `1×1` single-pane view and tapping again (`onTogglePane`) to restore the original multi-grid layout.
2. **User-Configurable Per-Orientation × Row-Count Sub-Chart Capacity**: Grouped setting matrix covering `横屏 / 竖屏 × 行数（1行 / 2行 / 3行）`, with options per group: `自动 / 0 / 1 / 2 / 3 / 4` (replacing fixed automatic-only clamping on 3-row landscape/portrait grids when user explicitly overrides).
3. **Multi-Grid Drawing Snap Loupe (`DrawingLoupeHostView` / `DrawingLoupeLayout`)**:
   - **Landscape (by column count)**:
     - `1` col -> `1/3` screen width.
     - `2` cols -> opposite `1/2` screen width, full height.
     - `3` cols -> `1/3` screen width, full height, handedness-aware: drawing in left col -> loupe in center col; drawing in right col -> loupe in center col; drawing in center col -> right-handed (`右手`, trade actions bottom-right) shows loupe in leftmost col, left-handed (`左手`, trade actions bottom-left) shows loupe in rightmost col.
   - **Portrait (by row count; ignores handedness)**:
     - `1` row -> `1/3` height, full width.
     - `2` rows -> opposite `1/2` height, full width.
     - `3` rows -> `1/3` height, full width: drawing in bottom row -> loupe in center row; center row -> loupe in top row; top row -> loupe in center row.
