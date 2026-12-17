# WP-A7 Durable State (`wp-a7-intraday-chart`)

## 1. Metadata & Provenance
- **Task ID**: `wp-a7-intraday-chart`
- **Package**: `WP-A7` (`P1-1a`: 当日分时图与五日分时，复用现有 v3 `1m` 数据)
- **Branch**: `feat/wp-a7-intraday-chart`
- **Base Commit (`origin/main`)**: `d703f7f4` (`PR #299`, includes `WP-A1..A6` and `WP-B1..B5`, `CONTRACT_VERSION = "1.24"`, Catalyst baseline `3069` / `281`)
- **Workflow Level**: `W2 — Standard` (`workflow-routing` V1.1.1)
- **Review Tier**: `L2 — Deep` (`review-routing` V1.8.2; 3 soft / 6 hard default rounds per gate; cumulative author family: `google`)
- **Incremental Spend**: `$0.00` cash
- **Current Stage**: `implementing_slices`
- **Authoritative Plan**: `docs/superpowers/plans/2026-12-17-wp-a7-intraday-chart.md` (v3 — `PASS` R3)

## 2. Requirements & Strict Scope Boundaries (`WP-A7` / `P1-1a`)
### In Scope
1. **当日分时图（`.oneDay`）与五日分时（`.fiveDay`）**：
   - Orthogonal session-transient `IntradayChartMode` per panel (`.off`, `.oneDay`, `.fiveDay`), leaving `Models.Period` (9 cases) untouched.
   - Reuses already-revealed atomic candles (`1m` in v3, graceful 80-slot `3m` support in v2/DebugSeed sets) with strict zero-future-leakage (`<= tick`).
   - Same-basis VWAP yellow average line (`amount / volume` when `barAvg ∈ [low, high]` else `close * volume` fallback), `previousClose` 0% baseline vertically centered (`baselineY == mainPlotFrame.midY`), symmetric +/- price and % axis ticks, minute volume bars, and A-share fixed session slots (`09:30`, `11:30/13:00`, `15:00` for 1-day; `MM-dd` + day dividers for 5-day).
2. **交易步进、十字光标与跨屏联动**：
   - Stepping/trading while active panel is in intraday mode advances by 1 atomic tick (`effectiveStepPeriod`).
   - Intraday crosshair snaps to revealed points only; cross-pane `CrosshairSyncBridge` broadcasts to sibling K-line panels and resolves incoming K-line timestamps within the 1d/5d window.
   - Drawing taps & horizontal pan/pinch are fail-closed/no-op on intraday panels; fused top bar tap-to-zoom and panel activation preserved.
3. **4 套皮肤零红绿泄露与两档文案脱敏**：
   - `IntradaySkinTokens` across `.normal` (light/dark), `.biReport`, `.grafana`, `.inkPaper` (dashed VWAP on `.inkPaper`, zero red/green leakage on all 3 stealth skins).
   - `DisplayTextSanitizer` neutral terms for intraday labels.
4. **全端 UI 控件**：
   - `SinglePanePeriodBar` leading `分时` / `五日` chips, `TrainingPeriodQuickSheet` segmented intraday picker, `TradeActionBar` / `ReviewControlBar` intraday badge display, external keyboard `t` shortcut, and drawing toast guard.

### Hard Red Lines (Prohibited)
- ❌ **NO** edits to `backend/**`, `CONTRACT_VERSION`, `Models.Period`, `AppDB` migrations, `docs/governance/m01-schema-versioning-contract.md`, or version assertions in `ModelsTests.swift` / `RenderStateBuilderTests.swift`.
- ❌ **NO** VPVR volume-by-price profile (belongs to `WP-A8`).
- ❌ **NO** unguarded iOS 18+ APIs (`IPHONEOS_DEPLOYMENT_TARGET = 17.6`).
- ✅ **0** compiler warnings in `ios/Contracts/Sources/`.
- ✅ **Manual PR Merge Gate**: Stop after green CI on PR and await human merge.

## 3. Progress & Work Package Checklist
- [x] Create branch `feat/wp-a7-intraday-chart` off `origin/main` (`d703f7f4`) and initialize durable state
- [x] Write formal Implementation Plan `docs/superpowers/plans/2026-12-17-wp-a7-intraday-chart.md`
- [x] Pass Independent L2 Plan Review (`PASS` R3)
- [ ] Slice 1: `IntradayChartMode`, `IntradaySkinTokens` (4 skins), `DisplayTextSanitizer`
- [ ] Slice 2: `IntradayRenderState` & `IntradayRenderBuilder`
- [ ] Slice 3: `TrainingEngine` intraday state/stepping, `KLineRenderState`, `RenderStateBuilder`, `KLineView+Intraday`, `ChartContainerView` & `CrosshairSync`
- [ ] Slice 4: UI controls (`SinglePanePeriodBar`, `TrainingPeriodQuickSheet`, `TradeActionBar`, `ReviewControlBar`, `TrainingView`, `TrainingKeyboardShortcutPolicy`)
- [ ] Slice 5: Unit & UIKit tests + Catalyst baseline & fixture sync
- [ ] Full local verification (`swift test`, Mac Catalyst cold test + gate, iOS Simulator app build, incremental `quality-check.sh`)
- [ ] Pass Independent L2 Pre-PR Review (`PASS`)
- [ ] Open focused PR and verify all 4 required GitHub checks green

## 4. Independent Review Ledgers (L2 — Deep)

### 4.1 Plan Review
- Status: **`PASS`** (Round 3 closed cleanly; target `docs/superpowers/plans/2026-12-17-wp-a7-intraday-chart.md` v3)
- Round 1:
  - Review: Plan Review v1 (`docs/superpowers/plans/2026-12-17-wp-a7-intraday-chart.md`)
  - Tier: `L2 — Deep`
  - Reviewer requested: `omp_review / opencode-go / glm-5.3 / high` -> fallback `omp_review / kimi-code / k3.1-pro / high`
  - Runtime observed: `providers=['kimi-code']`, `models=['k3.1-pro']`, `109` read-only tool calls (`glob`, `grep`, `read`), exit `0`, 5m3s, `stopReason='stop'`
  - Outcome: `CHANGES_REQUIRED` (1 Critical, 7 Major, 1 Minor)
  - Rounds: `1 / 3 / 6`
  - Failed invocations: `1` (`opencode-go/glm-5.3` HTTP 402 limit used up)
  - Fallback / escalation: Pool fallback `opencode-go` -> `kimi-code`
  - Budget extensions: `none`
  - Unresolved blockers: R1 #1 (crosshair sync contract), #2 (render early returns & observation), #3 (percentage axis math), #4 (trade marker <= tick guard), #5 (`t` key in `TrainingKeyboardShortcutBridge`), #6 (`SinglePanePeriodBar` state & sanitization), #7 (exhaustive period-change invalidation), #8 (Catalyst log redirection), Minor #9 (time axis & volume semantics) -> updated in v2
- Round 2:
  - Review: Plan Review v2 (corrective re-review)
  - Tier: `L2 — Deep`
  - Reviewer requested: `omp_review / kimi-code / k3.1-pro / high`
  - Runtime observed: `providers=['kimi-code']`, `models=['k3.1-pro']`, `113` read-only tool calls (`glob`, `grep`, `read`), exit `0`, 4m5s, `stopReason='stop'`
  - Outcome: `CHANGES_REQUIRED` (3 Major, 1 Minor — R1 #1/#3/#4/#5/#7/#9 closed)
  - Rounds: `2 / 3 / 6`
  - Failed invocations: `0`
  - Fallback / escalation: `none` (reused eligible `kimi-code`)
  - Budget extensions: `none`
  - Unresolved blockers: R2 #1 (fused top-bar geometry via `resolveFusedMainBand`), #2 (`KLineView.copySanitizationMode` intraday redraw), #3 (`ReviewControlBar` stored `copySanitizationMode`), Minor #4 (Catalyst subshell working directory) -> fixed in v3
- Round 3:
  - Review: Plan Review v3 (corrective re-review)
  - Tier: `L2 — Deep`
  - Reviewer requested: `omp_review / kimi-code / k3.1-pro / high`
  - Runtime observed: `providers=['kimi-code']`, `models=['k3.1-pro']`, `19` read-only tool calls (`glob`, `grep`, `read`), exit `0`, 1m20s, `stopReason='stop'`
  - Outcome: **`PASS`** (`VERDICT: PASS` — all R2 findings closed, 0 regressions)
  - Rounds: `3 / 3 / 6`
  - Failed invocations: `0`
  - Fallback / escalation: `none` (reused eligible `kimi-code`)
  - Budget extensions: `none`
  - Unresolved blockers: `none`

### 4.2 Pre-PR Review
- Status: `PENDING`
