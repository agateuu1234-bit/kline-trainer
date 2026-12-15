# WP-A5 Durable State (`wp-a5-ipad-multigrid-core`)

## 1. Metadata & Provenance
- **Task ID**: `wp-a5-ipad-multigrid-core`
- **Package**: `WP-A5` (`D2b-1`: iPad Multi-Grid `1×1~3×3` Layout Core, Active Red Border & Dynamic Per-Cell Sub-Chart Capacity)
- **Branch**: `feat/wp-a5-ipad-multigrid-core`
- **Base Commit (`origin/main`)**: `1bf67157` (includes PR #293 `WP-A4` and PR #294 `WP-B3`, `CONTRACT_VERSION = "1.23"`)
- **Workflow Level**: `W3 — Full` (`workflow-routing` V1.1.1)
- **Review Tier**: `L2 — Deep` (`review-routing` V1.8.2; 3 soft / 6 hard rounds per gate)
- **Current Stage**: `pre_pr_review`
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
- [ ] Pass L2 Pre-PR Review & open PR with non-programmer Chinese real-device checklist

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
- Status: `PENDING`
