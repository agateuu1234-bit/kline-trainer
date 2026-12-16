# WP-A6 Durable State (`wp-a6-ipad-multigrid-interactions`)

## 1. Metadata & Provenance
- **Task ID**: `wp-a6-ipad-multigrid-interactions`
- **Package**: `WP-A6` (`D2b-2`: iPad Multi-Grid Interactions, Custom Sub-Chart Capacity, Smart Snap Loupe, Period Swipe Feel & 9-Pane Perf/Shield Hardening)
- **Branch**: `feat/wp-a6-ipad-multigrid-interactions`
- **Base Commit (`origin/main`)**: `9ebd5af8ac0a8bf63927b532c650b6b86cbf9c38` (`9ebd5af8`, includes PR #295 `WP-B4` and PR #296 `WP-A5`, `CONTRACT_VERSION = "1.24"`)
- **Workflow Level**: `W3 — Full` (`workflow-routing` V1.1.1)
- **Review Tier**: `L2 — Deep` (`review-routing` V1.8.2; 3 soft / 6 hard default rounds per gate; cumulative author family: `google`)
- **Current Stage**: `implementation`
- **Authoritative Spec**: `docs/superpowers/specs/2026-12-16-wp-a6-ipad-multigrid-interactions-design.md` (v2 — `PASS` R2)
- **Authoritative Plan**: `docs/superpowers/plans/2026-12-16-wp-a6-ipad-multigrid-interactions.md` (v3 — `PASS` R3)

## 2. Requirements & Strict Scope Boundaries (`WP-A6` / `D2b-2`)
### In Scope
1. **多宫格单格临时放大 `1×1` 与一键还原原网格**：
   - Multi-grid cell header zoom button (`1×1` temporary zoom) & single-pane bar restore button (`还原网格`), preserving active red border and trade/hold/observe/step period binding.
   - Lossless restore to pre-zoom multi-grid template & `multiGridWindowStartIndex`.
   - Boundary convergence: rotation, iPad Split View narrow/wide resize, quick-sheet template change, period order/combination change, unfinished drawing draft confirmation — zero ghost zoom state or corrupted active cell.
   - Existing 2-pane `.dual <-> .single` toggle 100% zero regression.
2. **用户可自定义的副图上限配置（按横/竖屏 × 行数分组）**：
   - 6 independent groups: `横屏 / 竖屏 × 行数（1行 / 2行 / 3行）`.
   - Options per group: `自动 / 0 / 1 / 2 / 3 / 4` (legacy configs default losslessly to `自动`).
   - `自动` preserves WP-A5 height-based dynamic degradation verbatim; manual `0~4` enforces user cap (bounded by enabled indicator count).
   - Configured in both global `SettingsPeriodPaneView` and in-session `TrainingPeriodQuickSheet`.
   - iPhone portrait/landscape 100% zero regression; lossless decoding for legacy JSON/DB settings and pending sessions.
3. **多宫格画线节点调节吸附放大镜（`DrawingLoupeGeometry` / `DrawingLoupeView`）**：
   - **Landscape (by multi-grid column count)**:
     - `1` col: `1/3` screen width, full height (portrait/landscape single-pane dodging rule).
     - `2` cols: opposite `1/2` screen width, full height.
     - `3` cols: `1/3` screen width, full height; left col -> center col; right col -> center col; center col -> right-handed (`右手`) shows in leftmost col, left-handed (`左手`) shows in rightmost col.
   - **Portrait (by multi-grid row count, ignores handedness)**:
     - `1` row: `1/3` screen height, full width.
     - `2` rows: opposite `1/2` screen height, full width.
     - `3` rows: `1/3` screen height, full width; bottom row -> center row; center row -> top row; top row -> center row.
4. **多宫格上下滑切周期完整接入“图表手感与动效”设置**：
   - All legal multi-grid templates (`2×2`, `2×3`, `3×2`, `3×3`, etc.) execute full vertical swipe animations & boundary bounces honoring all 6 `PeriodSwipePreset`s, 3 `PeriodSwipeSpeedScale`s (`1.0x`, `1.35x`, `1.7x`), boundary bounce, unified haptics, mid-flight interruption chaining, and zero conflict with horizontal inertia.
   - Single-pane and dual-pane (vertical & horizontal) swipe feel 100% zero regression.
5. **9 屏多格性能治理与跨格画线护盾专项**：
   - Per-slot observation isolation & O(1) render fingerprint memoization in `3×3` so panning/pinching one cell avoids unnecessary synchronous redraws on the other 8 cells while keeping `CrosshairSyncBridge` synced cleanly.
   - Cross-cell drawing shield hardening: loupe suppression, temporary `1×1` zoom frame tracking, and fail-closed shield during unfinished-draft period switch confirmation alert — zero crashes, zero ghost lines, zero tap bleed-through.

### Hard Red Lines (Prohibited)
- ❌ **NO** `2×4`, `3×4`, or `> 9` cell templates.
- ❌ **NO** edits to `backend/**`, `CONTRACT_VERSION`, `docs/governance/m01-schema-versioning-contract.md`, or version assertions in `ModelsTests.swift` / `RenderStateBuilderTests.swift`.
- ❌ **NO** unguarded iOS 18+ APIs (`IPHONEOS_DEPLOYMENT_TARGET = 17.6`).
- ✅ **0** compiler warnings in `ios/Contracts/Sources/`.
- ✅ **100%** zero regression on iPhone portrait/landscape and existing 2-pane `.dual <-> .single` toggle.
- ✅ Keep new policies/geometry/animation models & unit tests in dedicated Swift files where practical.

## 3. Progress & Work Package Checklist
- [x] `git fetch origin main` & create branch `feat/wp-a6-ipad-multigrid-interactions` off `origin/main` (`9ebd5af8`)
- [x] Create durable state file `docs/superpowers/state/wp-a6-ipad-multigrid-interactions-state.md`
- [x] Write formal Design Spec & pass L2 Spec Review (`PASS`)
- [x] Write formal Implementation Plan & pass L2 Plan Review (`PASS`)
- [ ] Slice 1: Per-cell temporary `1×1` zoom & lossless restore
- [ ] Slice 2: Per-orientation × row-count custom sub-chart capacity (`自动 / 0~4`)
- [ ] Slice 3: Multi-grid drawing snap loupe geometry & host integration
- [ ] Slice 4: Multi-grid vertical period swipe animations & feel config integration
- [ ] Slice 5: 9-pane (`3×3`) render isolation & cross-cell drawing shield hardening
- [ ] Comprehensive Unit + UIKit tests & Catalyst baseline sync
- [ ] Full verification gates (`swift test`, `catalyst-gate.test.sh`, `catalyst-gate.sh`, `quality-check.sh`, iOS/iPadOS Simulator `xcodebuild`)
- [ ] L2 Pre-PR Review (`PASS`) & PR opened with non-programmer Chinese real-device acceptance checklist

## 4. Independent Review Ledgers (L2 — Deep)

### 4.1 Spec Review
- Status: `PASS` (Round 2 closed cleanly; target `docs/superpowers/specs/2026-12-16-wp-a6-ipad-multigrid-interactions-design.md` v2)
- Round 1:
  - Review: Spec Review v1 (`docs/superpowers/specs/2026-12-16-wp-a6-ipad-multigrid-interactions-design.md`)
  - Tier: `L2 — Deep`
  - Reviewer requested: `omp / opencode-go / glm-5.3 / high` -> fallback `omp / kimi-code / k3.1-pro / high`
  - Runtime observed: `providers=['kimi-code']`, `models=['k3.1-pro']`, `87` read-only tool calls, exit `0`, 4m51s, `stopReason='stop'`
  - Outcome: `CHANGES_REQUIRED` (5 Major)
  - Rounds: `1 / 3 / 6`
  - Failed invocations: `1` (`opencode-go/glm-5.3` HTTP 402 limit used up)
  - Fallback / escalation: Pool fallback `opencode-go` -> `kimi-code`
  - Budget extensions: `none`
  - Unresolved blockers: R1 #1 (post-mutation restore cleanup delta), #2 (lossless window vs changed zoomed period contract), #3 (unified preview snapshot & `previewSlotPeriods` plumbing), #4 (multi-grid `PeriodConveyorHostView` contracts), #5 (seeding `padSubChartCapacityConfig` in `seedChartIndicatorConfig`) -> all 5 fixed in Spec v2
- Round 2:
  - Review: Spec Review v2 (corrective re-review)
  - Tier: `L2 — Deep`
  - Reviewer requested: `omp / kimi-code / k3.1-pro / high`
  - Runtime observed: `providers=['kimi-code']`, `models=['k3.1-pro']`, `1` read-only tool call, exit `0`, 1m50s, `stopReason='stop'`
  - Outcome: **`PASS`** (`VERDICT: PASS` — all 5 R1 blockers resolved, 0 Critical/Major)
  - Rounds: `2 / 3 / 6`
  - Failed invocations: `0`
  - Fallback / escalation: `none` (reused eligible `kimi-code`)
  - Budget extensions: `none`
  - Unresolved blockers: `none`

### 4.2 Plan Review
- Status: `PASS` (Round 3 closed cleanly; target `docs/superpowers/plans/2026-12-16-wp-a6-ipad-multigrid-interactions.md` v3)
- Round 1:
  - Review: Plan Review v1 (`docs/superpowers/plans/2026-12-16-wp-a6-ipad-multigrid-interactions.md`)
  - Tier: `L2 — Deep`
  - Reviewer requested: `omp / opencode-go / glm-5.3 / high` -> fallback `omp / kimi-code / k3.1-pro / high`
  - Runtime observed: `providers=['kimi-code']`, `models=['k3.1-pro']`, `53` read-only tool calls, exit `0`, 3m15s, `stopReason='stop'`
  - Outcome: `CHANGES_REQUIRED` (6 Major, 1 Minor)
  - Rounds: `1 / 3 / 6`
  - Failed invocations: `1` (`opencode-go/glm-5.3` HTTP 402 limit used up)
  - Fallback / escalation: Pool fallback `opencode-go` -> `kimi-code`
  - Budget extensions: `none`
  - Unresolved blockers: R1 #1..#6 + Minor -> all fixed in Plan v2
- Round 2:
  - Review: Plan Review v2 (corrective re-review)
  - Tier: `L2 — Deep`
  - Reviewer requested: `omp / kimi-code / k3.1-pro / high`
  - Runtime observed: `providers=['kimi-code']`, `models=['k3.1-pro']`, `40` read-only tool calls, exit `0`, 1m43s, `stopReason='stop'`
  - Outcome: `CHANGES_REQUIRED` (2 Major)
  - Rounds: `2 / 3 / 6`
  - Failed invocations: `0`
  - Fallback / escalation: `none`
  - Budget extensions: `none`
  - Unresolved blockers: R2 #1 (mirrored `activeMultiGridStripSpec`/`activeMultiGridBounceSpec` teardown in `PeriodSwipeTransitionController`), #2 (`setDraftSwitchAlertShieldActive(false)` in `TrainingView.onDisappear`) -> fixed in Plan v3
- Round 3:
  - Review: Plan Review v3 (corrective re-review)
  - Tier: `L2 — Deep`
  - Reviewer requested: `omp / kimi-code / k3.1-pro / high`
  - Runtime observed: `providers=['kimi-code']`, `models=['k3.1-pro']`, `9` read-only tool calls, exit `0`, 32s, `stopReason='stop'`
  - Outcome: **`PASS`** (`VERDICT: PASS` — R2 blockers resolved, 0 Critical/Major)
  - Rounds: `3 / 3 / 6`
  - Failed invocations: `0`
  - Fallback / escalation: `none`
  - Budget extensions: `none`
  - Unresolved blockers: `none`

### 4.3 Pre-PR Review
- Status: `PENDING`
