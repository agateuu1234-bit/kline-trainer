# D1 Design Spec: WenHua-Style Dual/Single Pane Switching & Custom 9-Period Order with Dual-Track Persistence

- **Date:** 2026-12-07
- **Baseline:** `origin/main` @ `d924a791` (includes PR #269 `B2.5` indicator library & legend safe band, PR #272 line casing fix)
- **Branch:** `feat/d1-dual-single-pane-periods`
- **Target Scope:** iOS (`ios/Contracts`) milestone **D1** (final iPhone feature)
- **Governance:** `CONTRACT_VERSION = "1.19"`, `app.sqlite` `PRAGMA user_version == 10` (`0012_v1.19_trainingset_clock`), backend tests untouched.

---

## 1. Goals & Locked Product Semantics

1. **WenHua-Style Panel Top Bar Click-to-Toggle (Fused with B2.5 Legend Safe Band)**
   - Both upper and lower K-line panels render a compact clickable top header strip inside the top safe band (`mainSafeBandHeight`, above `mainPlotFrame.minY`) so it never overlaps candles or indicator overlays.
   - Left side displays the current period pill (`.shortLabel`) followed by B2.5 main-chart indicator legend items. Right side displays a minimal toggle glyph: `⤢` in dual-pane mode (expand to single-pane), `⤡` in single-pane mode (restore dual-pane).
   - Tapping anywhere on the top bar toggles between dual-pane and single-pane:
     - **Dual -> Single:** tapping upper panel top bar expands `.upper` (`paneMode = .single(.upper)`); tapping lower panel top bar expands `.lower` (`paneMode = .single(.lower)`).
     - **Single -> Dual:** tapping the visible panel top bar restores `.dual`.
   - **Single-to-Dual Auto-Pairing Rule:**
     - Restoring `.dual` from `.single(side)` pairs the currently visible single-pane period (`currentPeriod`) with its adjacent neighbor in the session's custom `sessionPeriodOrder`:
       - If `currentPeriod` is at index `0`: pair is `(order[0], order[1])`.
       - If `currentPeriod` is at `lastIndex`: pair is `(order[lastIndex - 1], order[lastIndex])`.
       - If `currentPeriod` is strictly in the middle (`0 < idx < lastIndex`): honor `singlePaneReturnSide` (the panel position `.upper`/`.lower` from which the user entered single-pane, or `.upper` by default when started in single-pane):
         - `singlePaneReturnSide == .upper` -> `(order[idx], order[idx + 1])`
         - `singlePaneReturnSide == .lower` -> `(order[idx - 1], order[idx])`
       - If `sessionPeriodOrder` has fewer than 2 available periods (e.g., degraded training set with only 1 non-empty period): keep `.single` and surface a non-blocking Toast (`当前训练集仅 1 个可用周期，保持单屏显示`).
     - When returning to dual-pane, `activePanel` is preserved on the panel displaying `currentPeriod` (or `.upper`/`.lower` matching where `currentPeriod` landed).

2. **Red Active Border (`activePanel`) & Trade/Review Action Bar**
   - **Dual-pane:** preserves existing `activePanel` red border (`Rectangle().strokeBorder(Color.red.opacity(0.45), lineWidth: 2)`). Normal/Replay buy/sell/hold and Review `stepReviewForward(panel:)` execute against `activePanel`'s period. Users can switch `activePanel` either via the bottom segmented picker (`[upper | lower]`) or by tapping the inactive chart panel in non-drawing mode.
   - **Single-pane:** the sole visible panel automatically receives the red border and becomes `engine.activePanel`. Both `TradeActionBar` and `ReviewControlBar` lock to the sole visible period (displaying a static period pill instead of the 2-segment picker so the hidden panel's period cannot be tapped or accidentally traded). All buy/sell/hold/step operations execute strictly on the visible panel's period. `tradeStripStillValid` and `TradeConfirmGuard` remain enforced; switching pane mode or period immediately invalidates any open `tradeStrip`.

3. **Single-Finger Vertical Swipe Period Switching (Aligned to `arbiter.onVerticalSwipe`)**
   - Retains `ChartGestureArbiter.onVerticalSwipe` (single-finger vertical swipe; never two-finger).
   - Replaces hardcoded `TrainingEngine.periodCombos` with `sessionPeriodOrder`:
     - **Dual-pane:** steps along adjacent pairs `(order[i], order[i+1])` derived directly from `sessionPeriodOrder` **without** imposing `upper < lower` (if the user ordered large -> small, e.g., `月线 -> 周线 -> 日线`, upper displays the larger period and lower displays the smaller period).
       - Note on swipe direction mapping (`SwipeDirection` -> `PeriodDirection` -> index delta): existing `ChartContainerView` maps `.up` (swipe up) -> `.toLarger` (`+1` along order) and `.down` (swipe down) -> `.toSmaller` (`-1` along order). Thus swiping up advances `i -> i + 1` along `sessionPeriodOrder`, and swiping down steps `i -> i - 1`.
     - **Single-pane:** steps `order[i]` one period at a time (`i -> i + 1` / `i -> i - 1`).
     - **Boundary / D31 Invariants:** at index `0` (going `-1`) or `lastIndex` (going `+1`), or when target candles are missing/empty, `switchPeriodCombo(direction:)` is a strict no-op (does not advance tick, does not bump revision, does not touch pending drawing anchors). When period(s) actually change, stops deceleration, resets offset via `.periodComboSwitched`, clears pending anchors, ends active node drag, clears selection, and re-arms visible/active panels cleanly (`restoreDrawingSessionAfterPeriodChange()`).

4. **9-Period Configuration & Settings Page (2-Card Minimal UI)**
   - Covers all 9 `Period` cases: `.m1, .m3, .m5, .m15, .m30, .m60, .daily, .weekly, .monthly`.
   - Entry: `首页设置 → 外观与偏好 → 周期与单双屏` (`SettingsRoute.periodPane`).
   - Settings detail view (`SettingsPeriodPaneView`) contains **strictly 2 core cards** (no extra "order preview" card):
     1. **`周期启用与顺序`**:
        - Checkboxes/toggles to enable/disable each of the 9 periods (**minimum 2 enabled periods enforced**; trying to disable when `enabledPeriods.count == 2` is blocked with a Toast `"至少保留 2 个周期"`).
        - Drag-to-reorder enabled periods (`onMove` / drag handle); top-to-bottom order defines both `(upper, lower)` pairing order and single-finger swipe order.
        - Lightweight quick actions: `小→大`, `大→小`, `全 9 周期`, `常用预设` (`3分 / 15分 / 60分 / 日线 / 周线 / 月线`).
     2. **`开局默认形态与周期`**:
        - 2-way segmented choice only: **`双屏（推荐）`** | **`单屏`** (never "single-upper / single-lower").
        - When `双屏（推荐）`: select default pair from enabled adjacent pairs `(order[i], order[i+1])` (factory default `60分 / 日线`).
        - When `单屏`: select 1 default period from enabled periods (factory default `日线`).
        - Automatic fallback + gentle Toast when disabling a period or reordering invalidates the previous default pair (no longer adjacent) or single-pane default (no longer enabled).

5. **Global vs In-Session Dual-Track Isolation**
   - **Global (`AppSettings.periodPaneConfig`):** persisted in `app.sqlite` `settings` table. Modifying global config **never** mutates or interrupts an active training/replay/review session; it is snapshotted only when starting a new session.
   - **In-Session (`TrainingEngine` runtime state + pending checkpoint):**
     - `TrainingView` top bar adds a compact `clock` button (`accessibilityIdentifier("trainingPeriodButton")`) alongside `指标` / `画图` / `结束`, hidden when `isDrawingActive` is true.
     - Tapping opens `TrainingPeriodQuickSheet` titled `本局周期设置` with subtitle `仅本局生效 · 不影响全局` and top-left `恢复全局` button.
     - In-session sheet supports enabling/disabling periods (min 2 available), drag-reordering, quick actions (`小→大`, `大→小`, `全 9 周期`, `常用预设`), and `恢复全局` (re-reads global config snapshot filtered for current `allCandles` and smoothly reconciles).
     - Any in-session period order / pane-mode / active-panel changes persist with `pending_training` / `pending_replay` (surviving app exit + "继续训练" / replay resume), never write back to global `AppSettings.periodPaneConfig`, and do not carry over to the next new session.

6. **v2 Cached Training Set Graceful Degradation**
   - Legacy `v2` sets (`PRAGMA user_version == 2`) only contain `[.m3, .m15, .m60, .daily, .weekly, .monthly]` (missing `.m1, .m5, .m30`).
   - At session initialization and in-session updates, `SessionPeriodPlanner` filters `order` by `{ period in !(allCandles[period] ?? []).isEmpty }`, preserving the user's exact relative ordering.
   - If the filtered list is empty, falls back to `commonPreset` filtered by `allCandles`, then `Period.allCases` filtered by `allCandles`.
   - If the filtered list has `< 2` periods (edge-case synthetic/fixture data), degrades gracefully to `.single(.upper)` on the sole available period without crashing or rendering an empty chart.
   - In `TrainingPeriodQuickSheet`, periods absent from `engine.allCandles` are shown disabled with `"当前训练组无数据"` and excluded from active session cycling.

---

## 2. Persistence & Schema Governance (Zero DDL Migration)

### 2.1 Constraint Analysis
- `Models.swift` locks `CONTRACT_VERSION = "1.19"`.
- `M01MatrixSyncGuardTests`, `UserVersionAssertionGuardTests` (`PRAGMA user_version == 10`), and `backend/tests/test_frozen_contract_texts.py` enforce exact sync between `CONTRACT_VERSION == "1.19"`, `0012_v1.19_trainingset_clock`, and frozen docs.
- User §2 explicitly forbids breaking `CONTRACT_VERSION = "1.19"` and existing backend tests.

### 2.2 Zero-DDL Storage Architecture
All persistence uses existing `app.sqlite` tables with **zero SQLite DDL changes** (`PRAGMA user_version` remains `10`, `CONTRACT_VERSION` remains `"1.19"`):

1. **Global Config (`settings` KV table):**
   - Key: `"period_pane_config"` in `SettingsDAOImpl`.
   - `SettingsDAOImpl.loadSettings(_ db:)` calls `PeriodPaneConfig.decodeTolerant(from: dict[keyPeriodPaneConfig])`. Missing, malformed, or out-of-range JSON safely falls back to `PeriodPaneConfig.default` (tolerant decode matching `drawing_global_defaults` and `chart_indicator_config`, never poisoning financial settings).
   - `SettingsDAOImpl.saveSettings(_ db:, settings:)`: if `normalized == .default`, deletes `"period_pane_config"` (preserving `DefaultSettingsDAOTests` exact row count = 4 when defaults are saved); otherwise writes JSON string via `INSERT OR REPLACE`.
   - `SettingsDAOImpl.repairAllToDefaults(_ db:)`: deletes `"period_pane_config"`.

2. **Pending Normal & Replay Session State (`settings` KV Sidecar Inside Same GRDB Write Transaction):**
   - `PendingTraining` and `PendingReplay` add `public var periodPaneState: SessionPeriodPaneState? = nil` (optional Codable property with default `nil`, preserving full source compatibility for existing callers/tests).
   - **Normal sidecar key:** `"pending_training_period_state"` storing JSON `{ "sessionKey": "<key>", "state": <SessionPeriodPaneState> }`.
     - Written inside `PendingTrainingRepositoryImpl.savePending(_ db:, pending:)` in the same SQLite write transaction (`if let state = p.periodPaneState { INSERT OR REPLACE ... } else { DELETE ... }`).
     - Read inside `PendingTrainingRepositoryImpl.loadPending(_ db:)`: verifies `envelope.sessionKey == row["session_key"]` and decodes tolerantly (`try?`). Mismatched key or corrupt JSON yields `nil` (falls back safely to `upperPeriod`/`lowerPeriod` + global/preset order; never throws `.dbCorrupted`).
   - **Replay sidecar key:** `"pending_replay_period_state"` storing JSON `{ "recordId": <Int64>, "startedAt": <Int64>, "state": <SessionPeriodPaneState> }`.
     - Written inside `PendingReplayRepositoryImpl.saveReplay(_ db:, replay:)` in the same write transaction.
     - Read inside `PendingReplayRepositoryImpl.loadReplay(_ db:)`: verifies `envelope.recordId == row["record_id"] && envelope.startedAt == row["started_at"]` and decodes tolerantly.
   - **Atomic Cleanup Symmetry:**
     - `PendingTrainingRepositoryImpl.clearPending(_ db:)` deletes `"pending_training_period_state"`.
     - `PendingReplayRepositoryImpl.clearReplay(_ db:)` deletes `"pending_replay_period_state"`.
     - `PendingReplayRepositoryImpl.clearReplay(_ db:, ifRecordId:)` deletes `"pending_replay_period_state"` if `db.changesCount > 0` (or when matching `record_id` was deleted).
     - `DefaultAppDB.clearPendingSlots(matchingFilename:)` and `DefaultAppDB.clearPendingSlots(matchingFilename:schemaVersion:)` delete `"pending_training_period_state"` / `"pending_replay_period_state"` in the same write transaction whenever the corresponding `pending_training` / `pending_replay` row is deleted (`db.changesCount > 0`).
     - `EpochRepositoryImpl.deleteArchivedEpoch(_ db:, id:)` deletes `"pending_replay_period_state"` whenever `DELETE FROM pending_replay ...` deletes a row (`db.changesCount > 0`).
   - **Settings Isolation Invariant:** `SettingsDAOImpl.loadSettings` ignores unknown keys in `settings` (including sidecar keys). `SettingsDAOImpl.repairAllToDefaults` does **not** touch pending slots, and tests that assert `SELECT COUNT(*) FROM settings` on fresh DBs or after `saveSettings` never invoke `savePending`/`saveReplay`, so sidecar keys are absent (`0` overhead).
   - **In-Memory Fakes:** `InMemoryPendingTrainingRepository` and `InMemoryPendingReplayRepository` preserve `PendingTraining` / `PendingReplay` structs verbatim, including `periodPaneState`.
   - **Replay Dirty Tracking:** `ReplayBaseline` in `TrainingSessionCoordinator+Replay.swift` captures and compares `engine.sessionPeriodPaneState` (in addition to `upper`, `lower`, `tick`, `ops`, `drawingsSig`, `defaultStyle`), ensuring pane switches or order changes in a fresh replay session trigger autosave.

---

## 3. Core Platform-Independent Models & Pure Functions

All new domain logic lives in `KlineTrainerContracts` (zero UIKit dependency) and is covered by host `swift test` unit tests.

### 3.1 `PanelId` Conformance (`Models.swift`)
- Update `public enum PanelId: String, Codable, Equatable, Hashable, Sendable { case upper, lower }`.

### 3.2 `PeriodPaneConfig.swift` (`Models/PeriodPaneConfig.swift`)
```swift
public enum DefaultPaneMode: String, Codable, Equatable, Hashable, Sendable {
    case dual
    case single
}

public struct PeriodPair: Codable, Equatable, Hashable, Sendable {
    public let upper: Period
    public let lower: Period
    public init(upper: Period, lower: Period)
}

public struct PeriodPaneReconcileResult: Equatable, Sendable {
    public let config: PeriodPaneConfig
    public let fallbackNotice: String?
}

public struct PeriodPaneConfig: Codable, Equatable, Sendable {
    public static let schemaVersion: Int = 1
    public static let minimumEnabledCount: Int = 2
    public static let allPeriodsSmallToLarge: [Period] = [.m1, .m3, .m5, .m15, .m30, .m60, .daily, .weekly, .monthly]
    public static let allPeriodsLargeToSmall: [Period] = Array(allPeriodsSmallToLarge.reversed())
    public static let commonPreset: [Period] = [.m3, .m15, .m60, .daily, .weekly, .monthly]
    public static let `default`: PeriodPaneConfig // enabledOrder = commonPreset, defaultPaneMode = .dual, defaultDualPair = (.m60, .daily), defaultSinglePeriod = .daily

    public var enabledOrder: [Period]
    public var defaultPaneMode: DefaultPaneMode
    public var defaultDualPair: PeriodPair
    public var defaultSinglePeriod: Period
}
```
Key pure behaviors:
- `normalized()`: deduplicates `enabledOrder` preserving order; if `< 2` periods, pads from `commonPreset` then `allPeriodsSmallToLarge` to at least 2; ensures `defaultDualPair` is a valid adjacent pair in `enabledOrder` (nearest pair fallback, preferring `(.m60, .daily)` if adjacent, else adjacent pair containing `defaultDualPair.upper` or `defaultDualPair.lower`, else middle/first pair); ensures `defaultSinglePeriod` is in `enabledOrder` (preferring `.daily`, else `enabledOrder.first!`).
- `adjacentPairs`: `zip(enabledOrder, enabledOrder.dropFirst()).map { PeriodPair(upper: $0, lower: $1) }`.
- `reconcile(afterEditing previous: PeriodPaneConfig, candidate: PeriodPaneConfig) -> PeriodPaneReconcileResult`: normalizes `candidate` and emits a user-friendly Chinese `fallbackNotice` if `defaultPaneMode == .dual` caused `defaultDualPair` to relocate or `defaultPaneMode == .single` caused `defaultSinglePeriod` to relocate.
- Mutation helpers: `toggling(_ period: Period) -> (config: PeriodPaneConfig, blockedReason: String?)`, `moving(fromOffsets: IndexSet, toOffset: Int)`, `sortedSmallToLarge()`, `sortedLargeToSmall()`, `resetAllNine()`, `resetCommonPreset()`.
- `encodeJSONString() -> String?` & `decodeTolerant(from raw: String?) -> PeriodPaneConfig` (strict type checks + field-level fallback, never throws).

### 3.3 `SessionPeriodState.swift` (`Models/SessionPeriodState.swift`)
```swift
public enum PaneDisplayMode: Codable, Equatable, Hashable, Sendable {
    case dual
    case single(PanelId)
}

public struct SessionPeriodPaneState: Codable, Equatable, Sendable {
    public var periodOrder: [Period]
    public var paneMode: PaneDisplayMode
    public var activePanel: PanelId
    public var singlePaneReturnSide: PanelId
}
```
Note: `PaneDisplayMode` implements custom `Codable` (`{"kind":"dual"}` / `{"kind":"single","panel":"upper"}`) for clean, human-readable, tolerant JSON roundtrips.

`SessionPeriodPlanner` pure functions:
1. `availableOrder(from desiredOrder: [Period], allCandles: [Period: [KLineCandle]]) -> [Period]`:
   - Deduplicates `desiredOrder` keeping only periods with non-empty `allCandles[p]`.
   - If empty, falls back to `PeriodPaneConfig.commonPreset` filtered by non-empty `allCandles`, then `PeriodPaneConfig.allPeriodsSmallToLarge` filtered by non-empty `allCandles`.
2. `adjacentPairs(from order: [Period]) -> [PeriodPair]`.
3. `pairForReturningToDual(currentPeriod: Period, preferredSide: PanelId, order: [Period]) -> (pair: PeriodPair, landedPanel: PanelId)?`:
   - Returns `nil` if `order.count < 2`.
   - Finds `idx` of `currentPeriod` in `order` (if missing, returns `(PeriodPair(upper: order[0], lower: order[1]), .upper)`).
   - `idx == 0` -> `(PeriodPair(upper: order[0], lower: order[1]), .upper)`.
   - `idx == order.count - 1` -> `(PeriodPair(upper: order[idx - 1], lower: order[idx]), .lower)`.
   - Middle index: if `preferredSide == .upper` -> `(PeriodPair(upper: order[idx], lower: order[idx + 1]), .upper)`; else -> `(PeriodPair(upper: order[idx - 1], lower: order[idx]), .lower)`.
4. `resolveInitialSessionState(config: PeriodPaneConfig, allCandles: [Period: [KLineCandle]], savedPending: SessionPeriodPaneState?, isResume: Bool = false, fallbackUpper: Period, fallbackLower: Period) -> (state: SessionPeriodPaneState, upper: Period, lower: Period)`:
   Three strictly disjoint resolution paths governed by `isResume` and `savedPending`:
   - **Fresh session (`isResume == false`, ignoring `savedPending`):** filters `config.enabledOrder` against `allCandles` (falling back to `commonPreset` / `allPeriodsSmallToLarge` filtered by `allCandles` if empty).
     - If `available.count == 1`: forces `.single(.upper)`, `activePanel = .upper`, `singlePaneReturnSide = .upper`, `upper = available[0]`, `lower = available[0]`.
     - If `config.defaultPaneMode == .dual` and `available.count >= 2`: uses `config.defaultDualPair` if adjacent in `available`; otherwise picks nearest valid adjacent pair in `available` (preferring pair matching `defaultDualPair.upper` or `defaultDualPair.lower`, else closest index). Sets `paneMode = .dual`, `activePanel = .lower`, `singlePaneReturnSide = .lower`.
     - If `config.defaultPaneMode == .single` and `available.count >= 2`: picks `config.defaultSinglePeriod` if in `available`, else closest period in `available`. Sets `paneMode = .single(.upper)`, `activePanel = .upper`, `singlePaneReturnSide = .upper`, `upper = target`, and `lower` = paired adjacent neighbor from `available` (keeping both panel models internally valid).
   - **Legacy pending resume (`isResume == true && savedPending == nil`):**
     - Constructs `order` from `config.enabledOrder` filtered by `allCandles` if `(fallbackUpper, fallbackLower)` is an adjacent pair in it; else from `PeriodPaneConfig.commonPreset` filtered by `allCandles` if `(fallbackUpper, fallbackLower)` is adjacent in it; else sets `order = availableOrder(from: PeriodPaneConfig.commonPreset, allCandles: allCandles)`.
     - Preserves `(fallbackUpper, fallbackLower)` in `.dual` (`activePanel = .lower`, `singlePaneReturnSide = .lower`) whenever both `fallbackUpper` and `fallbackLower` are non-empty in `allCandles` (even if not adjacent in `order`; `stepDual` safely no-ops until the user edits session order or toggles single->dual, which re-pairs cleanly from `order`). If either fallback period is empty in `allCandles`, reconciles to `available` via `reconcileAfterOrderChange` (falling back to `.single(.upper)` if `available.count < 2`).
   - **D1 pending resume (`isResume == true && savedPending != nil`):**
     - Filters `saved.periodOrder` against `allCandles` (`availableOrder`).
     - If `available.count < 2`: collapses to `.single(.upper)` on `available[0]`.
     - Otherwise validates `fallbackUpper`/`fallbackLower` against `allCandles` and restores `saved.paneMode`, `saved.activePanel`, and `saved.singlePaneReturnSide`, reconciling via `reconcileAfterOrderChange` only if stored periods became empty or (in `.dual`) are non-adjacent in `available`.
5. `stepDual(currentUpper: Period, currentLower: Period, direction: PeriodDirection, order: [Period], allCandles: [Period: [KLineCandle]]) -> PeriodPair?`:
   - Finds the unique/first index `i` where `(order[i], order[i+1]) == (currentUpper, currentLower)`.
   - Computes `target = (direction == .toLarger ? i + 1 : i - 1)`.
   - If `(currentUpper, currentLower)` is not an adjacent pair in `order`, `target` is out of bounds (`< 0` or `>= order.count - 1`), or either target period's candles in `allCandles` are missing/empty: returns `nil` (strict no-op).
   - Note: `reconcileAfterOrderChange` guarantees `(upper, lower)` is always an adjacent pair in `order` whenever `paneMode == .dual` and `order.count >= 2` (except legacy un-paired resume until toggled/edited).
6. `stepSingle(current: Period, direction: PeriodDirection, order: [Period], allCandles: [Period: [KLineCandle]]) -> Period?`:
   - Finds `i` where `order[i] == current`. `target = direction == .toLarger ? i + 1 : i - 1`. Guard bounds & non-empty `allCandles`.
7. `reconcileAfterOrderChange(newOrder: [Period], paneMode: PaneDisplayMode, upper: Period, lower: Period, activePanel: PanelId, singlePaneReturnSide: PanelId, allCandles: [Period: [KLineCandle]]) -> (state: SessionPeriodPaneState, upper: Period, lower: Period)`:
   - Filters `newOrder` by non-empty `allCandles`.
   - If `available.count < 2`: collapses to `.single(.upper)` on `available[0]`.
   - If `.single(side)`: keeps `current = (side == .upper ? upper : lower)` if in `available`, else `available[0]`; updates `upper`/`lower` consistently and keeps `activePanel = side`.
   - If `.dual`: keeps `activePeriod = (activePanel == .upper ? upper : lower)` if in `available`, else `available[0]`; checks if `(upper, lower)` is still an adjacent pair in `available`; if yes, keeps both; if no, re-pairs `activePeriod` with an adjacent neighbor in `available` using `pairForReturningToDual(currentPeriod: activePeriod, preferredSide: activePanel, order: available)`.

### 3.4 Single-Pane Loupe Geometry (`DrawingLoupeGeometry.swift`)
- Add:
  ```swift
  public enum LoupeCorner: Equatable, Sendable {
      case topLeft
      case topRight
  }
  ```
- Extend `DrawingLoupeState` with backward-compatible optional defaults:
  - `public let focalPointInPanel: CGPoint?` (default `nil`)
  - `public let topSafeInset: CGFloat` (default `24`)
- Add `DrawingLoupeLayout.singlePaneLoupeFrame`:
  ```swift
  public static func singlePaneLoupeFrame(
      panelFrame: CGRect,
      fingerPointInPanel: CGPoint?,
      topSafeInset: CGFloat,
      previousCorner: LoupeCorner? = nil
  ) -> (frame: CGRect, corner: LoupeCorner)
  ```
  - Computes loupe size:
    - `maxW = panelFrame.width - horizontalInset * 2`
    - `loupeWidth = min(max(150, floor(panelFrame.width * 0.46)), maxW)`
    - `loupeHeight = min(max(110, floor(panelFrame.height * 0.30)), max(0, panelFrame.height - topSafeInset - bottomInset - 8))`
    - Fail-closed returns `(.zero, .topLeft)` if panel bounds are non-finite or too small (`loupeWidth <= 0 || loupeHeight <= 0`).
  - Horizontal corner avoidance with `hysteresis: CGFloat = 20` around `midX = panelFrame.width * 0.5`:
    - If `fingerPointInPanel` is `nil` or non-finite -> `.topLeft`.
    - Ideal corner avoids the finger side: finger on left (`fingerX < midX`) -> `.topRight`; finger on right (`fingerX >= midX`) -> `.topLeft`.
    - Deterministic hysteresis rules:
      - If `previousCorner == nil`: `fingerX < midX ? .topRight : .topLeft`.
      - If `previousCorner == .topRight`: switch to `.topLeft` only when `fingerX > midX + 20`, otherwise stay `.topRight`.
      - If `previousCorner == .topLeft`: switch to `.topRight` only when `fingerX < midX - 20`, otherwise stay `.topLeft`.
  - Vertical placement: `y = panelFrame.minY + max(topSafeInset + 4, 28)` clamped so `y + loupeHeight <= panelFrame.maxY - bottomInset` (never overlaps top bar / B2.5 safe band and stays inside panel safe bounds).
  - `x`: `.topLeft -> panelFrame.minX + horizontalInset`, `.topRight -> panelFrame.maxX - horizontalInset - loupeWidth`.
- Add pure helper `DrawingLoupeLayout.focalPointInPanel`:
  ```swift
  public static func focalPointInPanel(
      sourceViewport: ChartViewport,
      focalCandleIndex: Double,
      focalPrice: Double,
      displayScale: CGFloat
  ) -> CGPoint?
  ```
  - Computes:
    - `x = sourceViewport.pixelShift + CGFloat(focalCandleIndex - Double(sourceViewport.startIndex)) * sourceViewport.geometry.candleStep`
    - `y = CoordinateMapper(viewport: sourceViewport, displayScale: displayScale).priceToY(focalPrice)`
  - Returns `nil` if `sourceViewport.geometry.candleStep <= 0` or `x` / `y` is non-finite.
- Update `DrawingLoupeLayout.buildState(...)` and `buildPendingPolylineState(...)` to accept `topSafeInset: CGFloat = 24` and populate `focalPointInPanel` via `DrawingLoupeLayout.focalPointInPanel(...)` and `topSafeInset`.
- Update `DrawingLoupeHostView` (`DrawingLoupeView.swift`) to accept `paneMode: PaneDisplayMode = .dual` and track coordinator `previousSinglePaneCorner: LoupeCorner?`:
  - In `.dual`: uses existing `DrawingLoupeLayout.loupeFrame(sourcePanel:upperFrame:lowerFrame:)` unchanged.
  - In `.single(let visiblePanel)`: picks `panelFrame = (visiblePanel == .upper ? upperFrame : lowerFrame)` and calls `DrawingLoupeLayout.singlePaneLoupeFrame(...)` with `state.focalPointInPanel` and `state.topSafeInset`. Stores returned `corner` into `previousSinglePaneCorner`; resets `previousSinglePaneCorner = nil` whenever `state == nil` or `paneMode == .dual`.
- `ChartContainerView.Coordinator` passes `topSafeInset: max(24, view.renderState.indicatorLegend?.mainSafeBandHeight ?? 24)` when calling `DrawingLoupeLayout.buildState` / `buildPendingPolylineState`.

### 3.5 Drawing & Text-Input Shield Pure Resolution (`DrawingShieldGeometry.swift`)
```swift
enum DrawingShieldResolution: Equatable, Sendable {
    case clearAll
    case pendingAll
    case resolved(upper: DrawingSession.PanelShieldState, lower: DrawingSession.PanelShieldState)
}

enum DrawingTextInputShieldResolution: Equatable, Sendable {
    case clearAll
    case hold
    case resolved(upper: CGRect?, lower: CGRect?)
}

enum DrawingShieldGeometry {
    static func resolveStyleShields(
        paneMode: PaneDisplayMode,
        stylePanelVisible: Bool,
        overlayFrame: CGRect?,
        upperFrame: CGRect?,
        lowerFrame: CGRect?
    ) -> DrawingShieldResolution

    static func resolveTextInputShields(
        paneMode: PaneDisplayMode,
        showsTextInputBar: Bool,
        overlayFrame: CGRect?,
        upperFrame: CGRect?,
        lowerFrame: CGRect?
    ) -> DrawingTextInputShieldResolution
}
```
- **Style-panel resolver (`resolveStyleShields`):**
  - If `!stylePanelVisible` -> `.clearAll`.
  - `.dual`: requires `overlayFrame`, `upperFrame`, and `lowerFrame`; missing any -> `.pendingAll` (fail-closed).
  - `.single(.upper)`: requires `overlayFrame` and `upperFrame` (ignores `lowerFrame`); sets `.lower` to `.unshielded` and computes intersection only for `.upper` (converted to panel-local rect or `.unshielded` if intersection is null/empty).
  - `.single(.lower)`: requires `overlayFrame` and `lowerFrame` (ignores `upperFrame`); sets `.upper` to `.unshielded` and computes intersection only for `.lower`.
- **Text-input bar resolver (`resolveTextInputShields`):**
  - If `!showsTextInputBar` -> `.clearAll`.
  - `.dual`: requires `overlayFrame`, `upperFrame`, and `lowerFrame`; missing any -> `.hold` (no-op matching existing `refreshTextInputShields` guard until dual geometry settles).
  - `.single(.upper)`: requires `overlayFrame` and `upperFrame` (ignores `lowerFrame`); sets `lower` to `nil` and computes panel-local intersection only for `upper`.
  - `.single(.lower)`: requires `overlayFrame` and `lowerFrame` (ignores `upperFrame`); sets `upper` to `nil` and computes panel-local intersection only for `lower`.
- **Hidden-panel frame policy in `ChartPanelsContainer`:**
  - On `.onChange(of: engine.paneMode)`: immediately clear the newly hidden panel's cached frame (`lowerPanelChartFrame = nil` when `.single(.upper)`, `upperPanelChartFrame = nil` when `.single(.lower)`), and invoke both `refreshShields()` and `refreshTextInputShields()` so neither shield ever waits on an unmounted panel or retains stale geometry across transitions.

---

## 4. Panel Top Bar & B2.5 Legend Safe Band Fusion

### 4.1 `IndicatorLegendLayout` Extension (`IndicatorLegendLayout.swift` & `+Wrapping.swift`)
Add:
```swift
public enum MainLegendTopBarStyle: Equatable, Sendable {
    case legacyTrailingPeriod
    case fusedLeadingPeriodTrailingToggle
}
```
Extend `IndicatorLegendData` & `MainLegendBandLayout` with backward-compatible defaults:
- `public let overflowBadgeRect: CGRect?` (default `nil`)
- `public let toggleIconRect: CGRect` (default `.zero`)
- `public let topBarRect: CGRect` (default `.zero`)

Extend `IndicatorLegendLayout.resolveMainBand(...)` and `IndicatorLegendLayout.build(...)` with `topBarStyle: MainLegendTopBarStyle = .legacyTrailingPeriod`:
- When `.legacyTrailingPeriod`: **zero behavior change** to existing callers and tests (`IndicatorLegendLayoutTests`, `IndicatorLegendScrollUIKitTests`, `IndicatorLegendUIKitTests`).
- When `.fusedLeadingPeriodTrailingToggle`:
  - Metrics for fused header bar:
    - `leadingPeriodReserve: CGFloat = 48` (left `6pt` pad + ~`36pt` period pill + `6pt` gap -> legend starts at `minX + 54`)
    - `trailingToggleReserve: CGFloat = 32` (`24pt` tap target / `16pt` icon at `maxX - 28` + `4pt` gap)
    - `minSingleRowSafeBandHeight: CGFloat = 24` (matches compact header bar height; `topPad = 5`, `rowHeight = 14`, `bottomPad = 5` -> `24pt` for 1 row, `40pt` for 2 rows)
    - `maxBandHeightRatio: CGFloat = 0.26`:
      - For `mainFrame.height >= 93`: `maxAllowed = floor(mainFrame.height * 0.26) >= 24`, accommodating standard `24pt` (1 row) / `40pt` (2 rows) safe band.
      - Compact single-row floor for `40 <= mainFrame.height < 93` (extreme dual-pane + 2-subchart split height): allows a single compact fused bar of height `min(24, max(18, floor(mainFrame.height * 0.45)))`, clamped `<= mainFrame.height - 20` (preserving `>= 20pt` plot height) so the period pill and `⤢`/`⤡` toggle remain visible and clickable instead of collapsing to `0`.
      - Fail-closed to `0` only when `mainFrame.height < 40` (or `width <= 86`).
  - Row 0 horizontal budget: `minX + 54` to `maxX - 32`.
  - Row 1+ horizontal budget (collapsed row 1 or expanded rows): `minX + 6` to `maxX - 8` (full width below the leading pill & trailing toggle icon!).
  - `overflowBadgeRect`: computed from the `+N` trailing pill width on the last collapsed row when `hasOverflow && !isExpanded`, expanded by `4pt` hit slop for comfortable tapping.
  - `topBarRect`: `CGRect(x: mainFrame.minX, y: mainFrame.minY, width: mainFrame.width, height: safeBandHeight)` when collapsed (covering the entire compact header/legend safe band so tapping anywhere inside it except `+N` triggers `onTogglePane`).
  - `toggleIconRect`: `CGRect(x: mainFrame.maxX - 32, y: mainFrame.minY, width: 32, height: min(safeBandHeight, 24))`.
  - `mainPlotFrame.minY = mainFrame.minY + safeBandHeight` automatically shifts all candles, grids, price ticks, overlays, and drawings below the fused bar—guaranteeing zero overlap.

### 4.2 `KLineView` Rendering (`KLineView.swift` & `KLineView+IndicatorLegend.swift` & `KLineView+AxisGrid.swift`)
- `KLineView` gains `public var showsFusedTopBar: Bool = false`, `public var paneDisplayMode: PaneDisplayMode = .dual`, and `public var isPanelActive: Bool = false`.
- When `showsFusedTopBar == true`:
  - `drawPeriodLabel(...)` skips the legacy floating top-right period corner badge (eliminating duplicate period text).
  - `drawFusedPanelTopBar(...)` draws inside `legend.topBarRect`:
    - Subtle header surface fill (`palette.background` / slightly elevated tint matching theme) + `0.5pt` bottom hairline separator (`palette.gridLine`).
    - Leading period pill at `x = mainFrame.minX + 6`, centered vertically in top `min(safeBandHeight, 24)` (`1分` .. `月线`) with active accent border/tint when `isPanelActive`.
    - Trailing toggle glyph centered in `legend.toggleIconRect`: crisp CoreText / `NSAttributedString` rendering of Unicode `"⤢"` when `paneDisplayMode == .dual` and `"⤡"` when `.single` (`13pt` medium, theme-aware secondary/primary tint, consistent on iOS & Mac Catalyst).
    - B2.5 indicator legend draws in its `legend.mainRows` rects (and expanded dropdown overlay below `topBarRect` when `isMainExpanded == true`), completely non-overlapping with the period pill and toggle icon.

### 4.3 `ChartContainerView` & `ChartGestureArbiter` Tap Routing
- `ChartContainerView` receives optional `onTogglePane: (() -> Void)? = nil` and `onActivatePanel: (() -> Void)? = nil` (default `nil` preserves 100% source compatibility for existing callers/tests).
- When `onTogglePane != nil`, `RenderStateBuilder.make` receives `topBarStyle: .fusedLeadingPeriodTrailingToggle`, and `KLineView` renders the fused top bar.
- In `ChartContainerView.Coordinator`:
  - `handleLegendTap(at point:in:)` (called by `arbiter.onHandleLegendTap` on tap):
    1. If `isMainLegendExpanded`:
       - If tap is in `legend.toggleIconRect` (top-right `⤢`/`⤡`): collapse `isMainLegendExpanded = false`, reset scroll, call `onTogglePane?()`, return `true`.
       - If tap is in `legend.mainHitRect` or `legend.topBarRect`: collapse `isMainLegendExpanded = false`, reset scroll, `rebuildRenderState`, return `true`.
    2. If `!isMainLegendExpanded`, `onTogglePane != nil`, and `legend.topBarRect.contains(point)`:
       - If `legend.hasMainOverflow`, `let badge = legend.overflowBadgeRect`, `badge.contains(point)`: expand `isMainLegendExpanded = true`, `rebuildRenderState`, return `true`.
       - Otherwise (tap anywhere else on the panel top bar — period pill, indicator summary, empty bar area, or `⤢`/`⤡` icon): call `onTogglePane?()`, return `true`! (In drawing mode, this consumes the tap before `onTap` so tapping the top bar never drops an accidental drawing anchor.)
    3. Fallback for legacy mode (`onTogglePane == nil`): preserves exact existing `B2.5` behavior.
  - **Design Note (Reconciling Whole-Bar Toggle with B2.5 Overflow Legend):**
    - Tapping anywhere across the top bar triggers single/dual pane toggle **except** tapping the small `+N` overflow badge when `hasMainOverflow` is true (which opens the B2.5 legend drawer so existing multi-indicator overflow access remains functional). Once the drawer is open, tapping `toggleIconRect` (`⤢`/`⤡`) collapses and toggles immediately, whereas tapping the drawer/header body collapses the drawer first without accidental pane switching.
  - Non-drawing chart body tap:
    - Add `onNonDrawingTap: (() -> Void)?` on `ChartGestureArbiter` (fired in `.noop` branch when `!crosshairMode`, `!remoteOwner`, and `onHandleLegendTap` returned `false`), wired to `onActivatePanel?()` in `Coordinator`.
    - Result: in dual-pane non-drawing mode, tapping an inactive panel's chart body sets `engine.setActivePanel(panel)` (moving the red border and bottom segmented picker to that panel!).

### 4.4 `DrawingEdgeTapPolicy` Adaptation
- In `TrainingView.topBarDrawingEdgeOverlay`: forwards top-bar bottom-slop taps to `engine.paneMode == .single(.lower) ? .lower : .upper` (instead of hardcoded `.upper`).
- In `ChartContainerView.Coordinator.tryForwardLowerPanelEdgeTap`: forwards upper-bottom-slop taps to `.lower` **only when `engine.paneMode == .dual`** (never forwards to a hidden `.lower` panel in single-pane mode!).

---

## 5. Engine, Coordinator & UI Architecture

### 5.1 `TrainingEngine` Extensions (`TrainingEngine.swift`)
Stored properties on `TrainingEngine`:
- `public private(set) var sessionPeriodOrder: [Period]`
- `public private(set) var paneMode: PaneDisplayMode`
- `public private(set) var activePanel: PanelId`
- `public private(set) var singlePaneReturnSide: PanelId`
- `public private(set) var periodStateRevision: Int = 0`

Initializer & Factory (`TrainingEngine.make` & `init`):
- Add backward-compatible defaulted parameters:
  - `initialSessionPeriodOrder: [Period]? = nil`
  - `initialPaneMode: PaneDisplayMode = .dual`
  - `initialActivePanel: PanelId = .lower`
  - `initialSinglePaneReturnSide: PanelId = .lower`
- When `initialSessionPeriodOrder == nil`, `SessionPeriodPlanner` derives a valid default order containing `(initialUpperPeriod, initialLowerPeriod)` as an adjacent pair (if both non-empty in `allCandles`) merged with `PeriodPaneConfig.commonPreset`, ensuring all existing tests constructing `TrainingEngine` with default args continue to pass seamlessly.
- If `allCandles` only has 1 non-empty period (e.g., `IndicatorLegendUIKitTests` with `[.m3: candles]`), `initialUpperPeriod == .m3, initialLowerPeriod == .m3` stays valid for existing direct `init` tests!
- Public methods on `TrainingEngine`:
  - `public var sessionPeriodPaneState: SessionPeriodPaneState` (computed getter)
  - `public func setActivePanel(_ panel: PanelId)` (in `.single(p)`, keeps `activePanel == p`)
  - `public enum PaneToggleOutcome: Equatable, Sendable { case toggled, stayedSingleOnlyOnePeriod }`
  - `@discardableResult public func togglePaneMode(for panel: PanelId) -> PaneToggleOutcome`:
    - Commits/cancels active text edit if needed, stops deceleration on hidden/all panels, clears crosshair if needed.
    - **If `.dual` -> `.single(panel)`:** sets `singlePaneReturnSide = panel`, `paneMode = .single(panel)`, `activePanel = panel`, bumps `periodStateRevision`. (Does NOT change periods, so D31 drawing session on `panel` remains armed and undisturbed!)
    - **If `.single(visiblePanel)` -> `.dual`:** calls `SessionPeriodPlanner.pairForReturningToDual(currentPeriod: period(of: visiblePanel), preferredSide: singlePaneReturnSide, order: sessionPeriodOrder)`.
      - If `nil` (`order.count < 2`): returns `.stayedSingleOnlyOnePeriod`.
      - Otherwise: updates `upperPanel.period = pair.upper`, `lowerPanel.period = pair.lower`, sets `paneMode = .dual`, `activePanel = landedPanel`, resets `.periodComboSwitched` + offset on the newly revealed (or period-changed) panel, keeps the previously visible panel's period intact if unchanged (or re-arms drawing session cleanly if either panel period changed / if entering dual requires arming both panels in drawing mode: whenever `drawingSession.drawingModeActive`, ensures both `.upper` and `.lower` are armed via `armPanelForDrawing` / fail-closed `endDrawingSessionIfActive()`).
      - Bumps `periodStateRevision`.
  - `public func applySessionPeriodOrder(_ desiredOrder: [Period])`:
    - Reconciles via `SessionPeriodPlanner.reconcileAfterOrderChange(...)` against `allCandles`.
    - If `upperPanel.period` or `lowerPanel.period` changed: calls `stopAllDeceleration()`, updates periods, reduces `.periodComboSwitched`, resets offsets, and runs `restoreDrawingSessionAfterPeriodChange()`.
    - Updates `sessionPeriodOrder`, `paneMode`, `activePanel`, `singlePaneReturnSide`, bumps `periodStateRevision`.
  - `public func resetSessionPeriodOrderToGlobal(_ config: PeriodPaneConfig)`:
    - Filters `config.enabledOrder` against `allCandles` and applies via `applySessionPeriodOrder(...)` (preserving current `paneMode` and staying in current session without mutating global config).
  - Updated `switchPeriodCombo(direction: PeriodDirection)`:
    - In `.dual`: uses `SessionPeriodPlanner.stepDual(...)`; updates both panels, resets `.periodComboSwitched` & offsets, calls `restoreDrawingSessionAfterPeriodChange()`.
    - In `.single(visiblePanel)`: uses `SessionPeriodPlanner.stepSingle(...)`; updates `visiblePanel`'s period (and mirrors or keeps other panel valid), reduces `.periodComboSwitched`, resets offset, calls `restoreDrawingSessionAfterPeriodChange()`.
    - Boundary or invalid/empty target: strict no-op (never touches pending drawing anchors).
  - Updated `stepReviewForward(panel requested: PanelId)`:
    - In `.single(visiblePanel)`: uses `visiblePanel` strictly (does not fall back to the hidden panel!).
    - In `.dual`: keeps existing fallback to other panel if requested is exhausted.
  - Updated `armPanelForDrawing` / `beginDrawingSession` / `restoreDrawingSessionAfterPeriodChange`:
    - **Crucial Single-Pane Invariant:** When `paneMode == .single(visiblePanel)`, the hidden panel's `KLineView` is unmounted (`renderBounds == .zero`), so `armPanelForDrawing` on the hidden panel will leave it un-armed! Therefore, `beginDrawingSession(tool:)` and `restoreDrawingSessionAfterPeriodChange()` must check:
      - In `.dual`: both `.upper` and `.lower` must be in `.drawing`.
      - In `.single(visiblePanel)`: `visiblePanel` must be in `.drawing` (hidden panel need not have non-zero `renderBounds`).
      - When toggling from `.single` -> `.dual` while `drawingSession.drawingModeActive` is true, `TrainingEngine.recordRenderBounds(panel:size:)` automatically arms `panel` once the newly mounted panel reports non-zero `renderBounds` in `.dual` if `panel` is not yet in `.drawing`, ensuring `.single -> .dual` transitions during drawing mode never leave a half-armed dual pane.

### 5.2 `TrainingSessionCoordinator` Integration
- `makeAndActivateNormalEngine`, `makeAndActivateFreshReplay`, and `buildReviewEngine` resolve initial session period/pane state using `SessionPeriodPlanner.resolveInitialSessionState(config: settings.settings.periodPaneConfig, allCandles: ..., savedPending: nil, isResume: false, ...)` and pass it into `TrainingEngine.make(...)`.
- `resumePending` and `resumePendingReplay` pass `pending.periodPaneState` and `isResume: true` into `SessionPeriodPlanner.resolveInitialSessionState(...)`, restoring exact `sessionPeriodOrder`, `paneMode`, `activePanel`, and `singlePaneReturnSide`.
- `saveProgress` and `saveReplayProgress` save `periodPaneState: engine.sessionPeriodPaneState` alongside `upperPeriod: engine.upperPanel.period` and `lowerPeriod: engine.lowerPanel.period`.
- Autosave cadence for `Normal` / `Replay`: `TrainingView` observes `engine.periodStateRevision` to trigger coalesced `lifecycle.autosave(immediate: false)` during rapid drag-reordering in `TrainingPeriodQuickSheet`, while explicit pane-mode toggles (`.onChange(of: engine.paneMode)`) and `TrainingPeriodQuickSheet.onDisappear` flush with `lifecycle.autosave(immediate: true)`.

### 5.3 UI Views (`TrainingView`, `ChartPanelsContainer`, `TradeActionBar`, `ReviewControlBar`, `SettingsPanel`, `SettingsPeriodPaneView`, `TrainingPeriodQuickSheet`)
1. **`SettingsRoute.swift` & `SettingsPanel.swift`:**
   - Add `case periodPane` to `SettingsRoute`.
   - Under `appearanceSection` (`外观与偏好`), add `NavigationLink(value: SettingsRoute.periodPane)` showing `"周期与单双屏"` and summary subtitle (e.g., `"双屏 · 60分 / 日线"` or `"单屏 · 日线"`).
2. **`SettingsPeriodPaneView.swift`:**
   - Pure content/formatter helpers (`SettingsPeriodPaneContent` host-tested) + thin SwiftUI `List` view with `.environment(\.editMode, .constant(.active))` (always-ready drag handles, smooth iPhone drag sorting via `onMove`) and **strictly 2 `Section`s**:
     - Section 1: `周期启用与顺序` (quick action buttons `小→大`, `大→小`, `全 9 周期`, `常用预设` + 9-row reorderable/toggleable list: enabled rows first in user order with drag handles + checkmark/toggle; disabled rows below with tap-to-enable). Attempting to disable when 2 remain triggers Toast `"至少保留 2 个周期"`.
     - Section 2: `开局默认形态与周期` (2-option segmented picker `双屏（推荐）` | `单屏`; conditional Picker for adjacent pairs when `.dual` or enabled periods when `.single`).
   - Any mutation calls `dependencies.settings.update { $0.periodPaneConfig = reconciled.config }`, surfaces `reconciled.fallbackNotice` via `ToastOverlay` if non-nil, and surfaces save errors cleanly.
3. **`TrainingPeriodQuickSheet.swift`:**
   - Sheet presented from `TrainingView` top bar `clock` icon (`accessibilityLabel("本局周期")`, `accessibilityIdentifier("trainingPeriodButton")`).
   - Navigation title `本局周期设置`, header note `仅本局生效 · 不影响全局`, top-left toolbar button `恢复全局`, top-right `完成`.
   - Shows quick actions (`小→大`, `大→小`, `全 9 周期`, `常用预设`), reorderable enabled available periods, disabled available periods, and unavailable periods (`allCandles[p]` empty) clearly greyed out with `"当前训练组无数据"`.
   - Changes call `engine.applySessionPeriodOrder(...)` immediately (live update on charts + triggers coalesced `lifecycle.autosave(immediate: false)` via `periodStateRevision`, flushed via `lifecycle.autosave(immediate: true)` on sheet dismissal), never touching `SettingsStore`.
4. **`TrainingView.swift` & `ChartPanelsContainer`:**
   - `TrainingView` removes local `@State private var activePanel` as source of truth and binds `activePanel` directly to `engine.activePanel` via `Binding(get: { engine.activePanel }, set: { engine.setActivePanel($0) })`.
   - **Source-guard placement constraint:** all new `.onChange(of: engine.paneMode)` and `.onChange(of: engine.periodStateRevision)` modifiers MUST be placed outside the source slice between `.onChange(of: engine.drawingSession.drawingModeActive) { _, _ in` and `.onChange(of: typeRowExpanded)` so `TrainingViewShellSourceGuardTests.drawingModeOnChangeStaysUnconditional` stays green.
   - `.onChange(of: engine.paneMode)` unconditionally clears:
     - `tradeStrip = nil` (preventing stale trade confirmations even when `activePanel` and periods did not change across dual <-> single),
     - `drawingSettingsPresented = false`,
     - `crosshairOwner` when it points to the newly hidden panel,
     - the hidden panel's cached frame (`lowerPanelChartFrame = nil` for `.single(.upper)`, `upperPanelChartFrame = nil` for `.single(.lower)`),
     - immediately calls `refreshShields()`, `refreshTextInputShields()`, and `lifecycle.autosave(immediate: true)`.
   - `ChartPanelsContainer` renders according to `engine.paneMode`:
     - `.dual`: `VStack(spacing: 0) { upperPanel; Divider(); lowerPanel }` (identical to today).
     - `.single(.upper)`: renders `upperPanel()` full-height.
     - `.single(.lower)`: renders `lowerPanel()` full-height.
   - `ChartPanelsContainer.refreshShields()` and `refreshTextInputShields()` delegate to `DrawingShieldGeometry.resolveStyleShields(...)` and `DrawingShieldGeometry.resolveTextInputShields(...)`, eliminating `.pending` / stale-frame deadlocks across `.dual <-> .single`.
   - `DrawingLoupeHostView` receives `paneMode: engine.paneMode`, switching seamlessly between dual-opposite-panel placement and single-pane finger-avoiding safe corner placement.
   - `TradeActionBar` & `ReviewControlBar` accept `paneMode: PaneDisplayMode = .dual`: in `.dual`, render the 2-segment picker; in `.single(visiblePanel)`, render a locked single-period badge (`Text((visiblePanel == .upper ? upperPeriod : lowerPeriod).shortLabel)`) so the hidden panel's period is never shown or selectable.
   - `TrainingView` presents Toast when `engine.togglePaneMode` returns `.stayedSingleOnlyOnePeriod`.

---

## 6. Invariants & Verification Plan

1. **Invariants:**
   - Blind-test top bar never leaks `stockName`, `stockCode`, or date range in Normal mode.
   - `CONTRACT_VERSION == "1.19"`, `PRAGMA user_version == 10`, `M01MatrixSyncGuardTests`, `UserVersionAssertionGuardTests`, and `backend/tests/test_frozen_contract_texts.py` remain 100% green without touching frozen docs or backend files.
   - Existing `TrainingViewShellSourceGuardTests` and `DrawingLayoutInvariantTests` remain satisfied (e.g., `TradeConfirmGuard.apply`, `tradeStrip = nil` unconditional on `drawingModeActive`, `BottomBarMetrics.height` parity across all 3 bottom bars, zero reflow when opening drawing overlay).
2. **Test & Build Gates:**
   - `swift test --package-path ios/Contracts` (host unit + persistence integration tests covering `PeriodPaneConfig`, `SessionPeriodPlanner`, `DrawingLoupeLayout.singlePaneLoupeFrame`, `DrawingShieldGeometry`, `IndicatorLegendLayout` fused top bar, `TrainingEngine` custom order / single-dual toggle / D31 drawing invariants / v2 degradation, `SettingsDAOImpl`, `PendingTrainingRepositoryImpl`, `PendingReplayRepositoryImpl`, `TrainingSessionCoordinator` snapshot isolation & resume roundtrip).
   - Mac Catalyst `xcodebuild build-for-testing` (including UIKit/SwiftUI `ChartContainerView`, `KLineView`, `TrainingView`, `SettingsPeriodPaneView`, `TrainingPeriodQuickSheet`).
   - iOS `xcodebuild build-for-running` (generic iOS Simulator / device build).
   - `pytest backend/tests/test_frozen_contract_texts.py` (confirming zero contract drift).

---

## 7. Spec Review Record

- **Review Stage:** Spec Design Review (`docs/superpowers/specs/2026-12-07-d1-dual-single-pane-periods-design.md`)
- **Tier:** L2 (cross-module UIKit/SwiftUI, `TrainingEngine`, SQLite persistence, drawing shields/loupe)
- **Round 1 (`2026-12-07`):**
  - Reviewer requested: OMP / `opencode-go` / `glm-5.3` / `high`
  - Runtime observed: `opencode-go/glm-5.3`, 96 read-only tool calls, `exit=0`, `stopReason=stop`, 0 errors
  - Outcome: `CHANGES_REQUIRED` (Rounds: `1 / 3 / 6`; 2 Major + 6 Minor findings covering text-input shields, hidden-panel frame clearing, deterministic rules for `stepDual` / `resolveInitialSessionState` / loupe hysteresis / CoreText `⤢`/`⤡`, `focalPointInPanel`, compact `<93pt` top bar, overflow `+N` reconciliation, `paneMode` cleanup, autosave coalescing, and `TrainingViewShellSourceGuardTests` placement)
- **Round 2 (`2026-12-07`):**
  - Reviewer requested: OMP / `opencode-go` / `glm-5.3` / `high`
  - Runtime observed: `opencode-go/glm-5.3`, 98 read-only tool calls (`read: 41, glob: 15, grep: 42`), `exit=0`, `stopReason=stop`, 0 errors
  - Outcome: **`PASS`** (Rounds: `2 / 3 / 6`; all Round 1 M1/M2 & m1–m6 findings verified closed against actual codebase; 0 unresolved blockers; 3 minor implementation notes carried forward to Plan: (1) check `enum PanelId: String, Codable, Equatable, Sendable` compilation first and avoid redundant `Hashable` if compiler flags redundant conformance, (2) split `paneMode` cleanup cleanly across `TrainingView` (`tradeStrip`, `drawingSettingsPresented`, `crosshairOwner`, `autosave`) and `ChartPanelsContainer` (cached frame clears + `refreshShields`/`refreshTextInputShields`), (3) align exact symbol names `DrawingSession.PanelShield` and `recordRenderBounds(_ bounds: CGRect, panel: PanelId)`, pin `leadingPeriodReserve = 54`, and pin deterministic hidden-panel period choice in single-pane initialization/`stepSingle`).
