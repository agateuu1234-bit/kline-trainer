# 训练组 ↔ App 契约对齐（切片二 · App 侧）Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Align the iOS/SwiftPM App side (`KlineTrainerContracts`, `KlineTrainerPersistence`, `DebugFixtureData`), cross-end fixture integration, top-level `CONTRACT_VERSION` (`"1.15"` → `"1.16"`), tri-party version/wording guards, and Catalyst/App CI baselines with the Slice 1 v2 training-set contract in 8 atomic, green-every-commit tasks.

**Architecture:** Extract one shared pure-Swift domain namespace `TrainingSetPeriodSemantics` in `KlineTrainerContracts` (single source of truth for `Asia/Shanghai` calendar `periodEnd`, `derivedEndGlobalIndex`, `coverageEnd`, `candleHasStarted`, and `validateAllCandles`) consumed identically by both readers, partial synthesis, render state resolution, marker placement, pan linkage, and `DebugFixtureData`. Layer schema version gating (`user_version == 2` → `.versionMismatch`) before reader validation (`loadAllCandles()` → `.dbCorrupted`), evict corrupt caches across all 5 `TrainingSessionCoordinator` entry points without touching physical `app.sqlite`, and pass resolved visible marker indices (`ResolvedMarker`) from `RenderStateBuilder.make` through `KLineView.draw(_:)` into `KLineView+Markers`.

**Tech Stack:** Swift 6.0 (`KlineTrainerContracts` / `KlineTrainerPersistence` SwiftPM), GRDB 6.x, ZIPFoundation 0.9.x, Swift Testing & XCTest, Xcode 16+ (Mac Catalyst & iOS Simulator), Python 3 / pytest.

**Spec:** [docs/superpowers/specs/2026-12-02-trainingset-slice2-app-contract-design.md](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/轨道D/docs/superpowers/specs/2026-12-02-trainingset-slice2-app-contract-design.md)

---

## Global Constraints

- **Delivery & Three Independent Sequencing Gates (Spec §1.2):** Single-PR delivery on `feat/trainingset-slice2-app-contract` (no split). Three independent release gates remain enforced:
  1. **Merge to `main` Gate:** Spec, Plan, and branch coding proceed in parallel, EXCEPT this branch MUST NOT merge to `main` until **Track B Slice 1 P4-3 has officially merged to `main` AND NAS inventory switch to v2 is confirmed with empirical evidence**.
  2. **`api` / External Entry Gate:** MUST NOT restart Feiniu NAS `api` or open external entry until **Slice 2 is merged, the v2-compatible App is deployed to device, the cross-end shared fixture end-to-end chain passes, AND the user explicitly confirms**.
  3. **`scheduler` / Generator CLI Gate:** MUST remain stopped until BOTH **(a) the v2-compatible App is deployed** (independent of `api`/external entry release) **AND (b) the independent host/container `file_path` semantics issue (Slice 1 §§3.4, 7 #8) is separately resolved**.
- **Parallel Isolation Forbidden Zones (Spec §1.3):** NEVER modify `ios/**/Drawing/*`, `ios/**/UI/Drawing*`, `**/DrawingTypeOverlay.swift`, `RenderStateBuilder.swift:80-163`, or `KLineView.swift:138-142,149-159` (Track A); `docs/runbooks/**`, `backend/rebuild_training_sets.py`, `backend/generate_rebuild_sql.py` (Track B); `backend/qmt_fetch*.py`, `backend/qmt_manifest.py`, `backend/qmt_pool.py`, `backend/qmt_fsroot.py` (Track C); or any real NAS host / `api` / `scheduler`.
- **Timezone & Weekly Arithmetic:** Always use `TimeZone(identifier: "Asia/Shanghai")!` and `Calendar(identifier: .gregorian)`. Compute weekly Sunday via `pyWeekday = (weekday + 5) % 7; daysToSunday = 6 - pyWeekday`. NEVER use fixed `secondsFromGMT: 8 * 3600` or `yearForWeekOfYear`.
- **Swift 6 Concurrency & Source Compatibility:** `public let resolvedMarkers: [ResolvedMarker]?` on `KLineRenderState` MUST NOT carry an inline `= nil` property initializer (default value lives in `init(..., resolvedMarkers: [ResolvedMarker]? = nil)` only). Keep `NodeDragPixelEvidenceTests.swift:173-185` untouched.
- **Cross-End Fixture Rule:** Directly load committed `tests/contract-fixtures/training-set/999002.SZ_1774972800.zip` (never recreate/modify it and never hardcode its CRC32).
- **CI Gate Execution Rule:** Both `xcodebuild ... | tee ...` commands (Catalyst & iOS App) MUST enable `set -o pipefail` in the same shell and exit `0` before verifying logs or syncing Catalyst fixtures.

## Review Focus

1. **`resolvedMarkers == []` vs `nil` fallback (`KLineView+Markers`):** With `w1` visible and `engine.markers` containing ONLY an out-of-week deleted `.sell` marker (`resolvedMarkers == []`), `RenderStateBuilder.make → KLineView.draw(_:)` must NOT fall back to `MarkersLayout.markerPlacements` (no green dot on `w1`), whereas the same slice with `resolvedMarkers: nil` renders the green `.sell` dot → pinned, Catalyst-verified, and red-proofed in **Task 5** (`V8-4`) & re-verified in **Task 8**.
2. **Pre-axis close-labelled (`15m`/`60m`) candles vs in-window gaps + full OHLC numeric invariants:** `i > 0`, `c.datetime < m3[0].datetime`, `endGlobalIndex == 0` (`s == 0`) must PASS, while `c.datetime >= m3[0].datetime` in a gap (`s > endGlobalIndex`) or any OHLC ordering (`high < max`, `low > min`) or non-finite/negative `amount` violation must throw `.dbCorrupted` → pinned in **Task 1** & **Task 3**.
3. **Physical `app.sqlite` & healthy cache isolation red-line:** Under real on-disk `app.sqlite` + real `DefaultFileSystemCacheManager` + real healthy v2 file on disk, corrupted `pending_training.position_data` or tampered `records.profit` throws `.dbCorrupted` while leaving the healthy cached training set untouched and the `records` row readable after re-opening `app.sqlite` → pinned in **Task 4**.
4. **Cross-year weekly `periodEnd` boundary:** A week spanning Dec 29 – Jan 4 where `yearForWeekOfYear` differs from calendar year must resolve Sunday `23:59:59` in `Asia/Shanghai` without off-by-year errors → pinned in **Task 1**.
5. **Unstarted panel (`effectiveCurrentCandleIndex == nil`) in real engine pan-linkage & pinch:** `applyPinch` must no-op without divide-by-zero; `PanLinkage.rightEdgeCoverageEnd` must return `nil` and real `beginPan` / `applyPanOffset(..., bounds:)` must leave follower `offset` unchanged and finite without dragging follower to epoch `0` → pinned in **Task 5** & **Task 6**.

---

## File Structure

- **Create:**
  - `ios/Contracts/Sources/KlineTrainerContracts/Models/TrainingSetPeriodSemantics.swift` — pure semantic helpers + shared `validateAllCandles(_:)`
  - `ios/Contracts/Tests/KlineTrainerContractsTests/TrainingSetPeriodSemanticsTests.swift` — calendar `periodEnd`, `derivedEndGlobalIndex`, `coverageEnd`, `candleHasStarted`, and full numeric/structural validator tests
  - `ios/Contracts/Tests/KlineTrainerPersistenceTests/CoordinatorDiskEvictionRedlineTests.swift` — on-disk `app.sqlite` + `DefaultFileSystemCacheManager` V7 red-line tests
  - `ios/Contracts/Tests/KlineTrainerContractsTests/Render/KLineViewMarkerResolutionPixelTests.swift` — `#if canImport(UIKit)` Swift Testing `@Test` V8 pixel regressions (`V8-1`..`V8-4`)
  - `ios/Contracts/Tests/KlineTrainerPersistenceTests/CrossEndContractFixtureIntegrationTests.swift` — V10 shared `999002.SZ_1774972800.zip` integration
- **Modify (Sources):**
  - `ios/Contracts/Sources/KlineTrainerPersistence/DefaultZipExtractor.swift` & `ios/Contracts/Sources/KlineTrainerContracts/DownloadAcceptance/ZipExtracting.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/DownloadAcceptance/DownloadAcceptanceRunner.swift` (`TRAINING_SET_SCHEMA_VERSION = 2`)
  - `ios/Contracts/Sources/KlineTrainerPersistence/DebugFixtures/DebugTrainingSetWriter.swift` & `DebugFixtureData.swift`
  - `ios/Contracts/Sources/KlineTrainerPersistence/DefaultTrainingSetReader.swift` & `ios/Contracts/Sources/KlineTrainerContracts/PreviewFakes/PreviewTrainingSetReader.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator.swift` (`:1364` `TRAINING_SET_SCHEMA_VERSION`, `:1405` `startYearMonth`, 5 `loadAllCandles()` evictions)
  - `ios/Contracts/Sources/KlineTrainerContracts/Render/PartialAggregateCandle.swift`, `MarkersLayout.swift`, `KLineRenderState.swift`, `RenderStateBuilder.swift` (candle/viewport/marker paths ONLY, NEVER `:80-163`), `KLineView+Markers.swift`, `KLineView.swift` (`:143-144` ONLY)
  - `ios/Contracts/Sources/KlineTrainerContracts/ChartEngine/PanLinkage.swift` & `TrainingEngine/TrainingEngine.swift` (`:802-814`, `:1016-1025`, `:1110`, `:1731-1745`)
  - `ios/Contracts/Sources/KlineTrainerContracts/Models/Models.swift` (`CONTRACT_VERSION = "1.16"`)
- **Modify (Governance / Guards / Tests / CI Baselines):**
  - `backend/qmt_pilot_db.py`, `backend/tests/test_frozen_contract_texts.py`, `docs/governance/m01-schema-versioning-contract.md`, `kline_trainer_modules_v1.4.md`
  - Affected Swift tests & fixtures listed per task + `.github/scripts/catalyst-uikit-baseline.txt`, `.github/scripts/catalyst-total-baseline.txt`, `.github/scripts/catalyst-gate.test.sh:620-628`, `.github/scripts/fixtures/pass-main-current.log`, `.github/scripts/fixtures/all-passed.tests.json`

---

### Task 1: `TrainingSetPeriodSemantics` Shared Pure Functions & Validator

**Files:**
- Create: `ios/Contracts/Sources/KlineTrainerContracts/Models/TrainingSetPeriodSemantics.swift`
- Test: `ios/Contracts/Tests/KlineTrainerContractsTests/TrainingSetPeriodSemanticsTests.swift`

**Interfaces:**
- Consumes: `Period`, `KLineCandle`, `AppError.persistence(.dbCorrupted)` in `KlineTrainerContracts`
- Produces:
  - `public enum TrainingSetPeriodSemantics: Sendable` with:
    - `public static let closeLabelledPeriods: Set<Period>` (`.m3, .m15, .m60`)
    - `public static func isCloseLabelled(_ period: Period) -> Bool`
    - `public static let shanghaiTimeZone: TimeZone` (`Asia/Shanghai`) & `shanghaiCalendar: Calendar`
    - `public static func startYearMonth(from startDatetime: Int64) -> (year: Int, month: Int)`
    - `public static func periodEnd(datetime: Int64, period: Period) -> Int64`
    - `public static func derivedEndGlobalIndex(datetime: Int64, period: Period, m3Datetimes: [Int64]) -> Int`
    - `public static func coverageEnd(candle: KLineCandle, m3: [KLineCandle]) -> Int64`
    - `public static func candleHasStarted(at idx: Int, in candles: [KLineCandle], m3: [KLineCandle], tick: Int) -> Bool`
    - `public static func resolveCandidate(in candles: [KLineCandle], m3: [KLineCandle], tick: Int) -> (candidateIdx: Int, hasStarted: Bool)`
    - `public static func resolveCandidateAndCoverage<C: RandomAccessCollection>(in candles: C, m3: [KLineCandle], tick: Int) -> Int? where C.Element == KLineCandle, C.Index == Int`
    - `public static func validateAllCandles(_ data: [Period: [KLineCandle]]) throws`

- [ ] **Step 1: Write the failing unit tests in `TrainingSetPeriodSemanticsTests.swift`**

Write tests covering:
- `closeLabelledAndTimezone`: `.m3/.m15/.m60` close-labelled, `.daily/.weekly/.monthly` opening-side; `shanghaiTimeZone.identifier == "Asia/Shanghai"`; `startYearMonth` across DST-historical dates & midnight boundaries.
- `periodEndCalendarSemantics`: `.m15`/`.m60` passthrough; `.daily` `23:59:59` Asia/Shanghai; `.weekly` `6 - pyWeekday` Sunday `23:59:59` including cross-year Mon `2025-12-29` → Sun `2026-01-04 23:59:59`; `.monthly` leap Feb 2024 → `29` / Feb 2026 → `28`.
- `derivedEndGlobalIndexClampsAndBisects`: pre-axis `0`, exact match, hole skip, post-axis `count - 1`.
- `coverageEndZeroBucketStrictlyIncreasingAndAxisOrder`: pre-axis monthly rows at `0` have `coverageEnd == periodEnd` (strictly increasing); axis rows have `coverageEnd == m3[endGlobalIndex].datetime`.
- `candleHasStartedAndResolveCandidate`: `999002.SZ` `monthly [0, 0, 17, 23]` at `tick == 0` yields `candidateIdx == 2, hasStarted == true`; deleted-week gap `w0`/`w1` yields `hasStarted == false` and `resolveCandidateAndCoverage == nil`.
- `validateAllCandlesRulesAndNumericInvariants`:
  - Pre-axis close-labelled (`i > 0`, `c.datetime < m3[0].datetime`, `endGlobalIndex == 0`) PASSES;
  - In-window close-labelled gap (`c.datetime >= m3[0].datetime`, `s > endGlobalIndex`), `globalIndex != nil` on non-`.m3`, duplicate monthly bucket `01-01`/`01-02`, non-strict `datetime` on `.daily`, `endGlobalIndex != derived`, `c.period != key` throw `.dbCorrupted`;
  - All existing numeric invariants: non-finite/non-positive OHLC, OHLC ordering violations (`high < open`, `high < close`, `high < low`, `low > open`, `low > close`), `volume < 0`, non-finite optional indicators or `amount`, and `amount < 0` throw `.dbCorrupted`.

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --package-path ios/Contracts --filter TrainingSetPeriodSemanticsTests`
Expected: FAIL (compile error: `cannot find 'TrainingSetPeriodSemantics' in scope`).

- [ ] **Step 3: Implement `TrainingSetPeriodSemantics.swift`**

Implement Spec §§3 & 4.3 algorithms plus ALL existing numeric/structural reader checks (from `DefaultTrainingSetReader.swift:97-115` and `PreviewTrainingSetReader.swift:75-92`):
- `periodEnd`: close-labelled returns `datetime`; opening-side uses `shanghaiCalendar` with `(weekday + 5) % 7` for `.weekly` Sunday and `range(of: .day, in: .month, for: dayStart)!.count` for `.monthly`, setting `23:59:59`.
- `derivedEndGlobalIndex`: bisect-right on `m3Datetimes` clamped to `[0, m3Datetimes.count - 1]`.
- `coverageEnd`, `candleHasStarted`, `resolveCandidate`, `resolveCandidateAndCoverage`: Spec §3 #5–#6.
- `validateAllCandles(_ data: [Period: [KLineCandle]]) throws`:
  1. Per-period pass (`list` for `period`): verify `c.period == period`, finite/positive `open/high/low/close`, **`c.high >= max(c.open, c.close, c.low)` and `c.low <= min(c.open, c.close, c.high)`**, `c.volume >= 0`, all optional `[c.amount, c.ma66, c.bollUpper, c.bollMid, c.bollLower, c.macdDiff, c.macdDea, c.macdBar]` finite if non-`nil`, `c.amount >= 0` if non-`nil`, strict `datetime` increasing across ALL periods (`c.datetime > prevDatetime`), non-negative `c.endGlobalIndex`, and for `period != .m3`: **`c.globalIndex == nil`** AND **`periodEnd(datetime: c.datetime, period: period)` strictly increasing**.
  2. Global `.m3` & cross-period checks: empty `data` allowed; non-empty without `.m3` throws `.dbCorrupted`; `.m3` enforces `globalIndex == endGlobalIndex == i`; for `period != .m3`, enforces `c.endGlobalIndex <= m3Max`, exact upper bound `c.endGlobalIndex == derivedEndGlobalIndex(datetime: c.datetime, period: period, m3Datetimes: m3Dts)`, and semantic lower bound `s <= c.endGlobalIndex` (opening-side `m3.partitioningIndex { $0.datetime >= c.datetime }`; close-labelled `i == 0 ? 0 : m3.partitioningIndex { $0.datetime > candles[i - 1].datetime }`).

- [ ] **Step 4: Run full host Swift test suite to verify green intermediate commit and commit**

Run: `swift test --package-path ios/Contracts`
Expected: PASS (all targets green).

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/Models/TrainingSetPeriodSemantics.swift ios/Contracts/Tests/KlineTrainerContractsTests/TrainingSetPeriodSemanticsTests.swift
git commit -m "feat(contracts): add TrainingSetPeriodSemantics single source of truth"
```

---

### Task 2: Zip Extension Relaxation, Schema Version `2` & Schema Callers Atomic Update

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/DownloadAcceptance/ZipExtracting.swift:1-23`
- Modify: `ios/Contracts/Sources/KlineTrainerPersistence/DefaultZipExtractor.swift:13-50`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/DownloadAcceptance/DownloadAcceptanceRunner.swift:12-15`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator.swift:1360-1365,1403-1411`
- Modify: `ios/Contracts/Sources/KlineTrainerPersistence/DebugFixtures/DebugTrainingSetWriter.swift:4-5`
- Test & Fixture Cutover (SAME commit so intermediate state is 100% green):
  - `ios/Contracts/Tests/KlineTrainerPersistenceTests/DefaultZipExtractorTests.swift`
  - `ios/Contracts/Tests/KlineTrainerPersistenceTests/TrainingSetSQLiteFixture.swift:12` (`userVersion: Int = 2` ONLY in this task; keep default `candles` compatible until Task 3 flips reader rules)
  - `ios/Contracts/Tests/KlineTrainerPersistenceTests/TrainingSetSQLiteFixtureTests.swift:23`
  - `ios/Contracts/Tests/KlineTrainerPersistenceTests/DefaultTrainingSetDBFactoryTests.swift`
  - `ios/Contracts/Tests/KlineTrainerPersistenceTests/DefaultTrainingSetReaderTests.swift` (`expectedSchemaVersion: TRAINING_SET_SCHEMA_VERSION`)
  - `ios/Contracts/Tests/KlineTrainerPersistenceTests/HappyPathIntegrationTests.swift:36` (`expectedSchemaVersion: TRAINING_SET_SCHEMA_VERSION`)
  - `ios/Contracts/Tests/KlineTrainerPersistenceTests/DownloadAcceptanceRunnerIntegrationTests.swift` (`meta.schemaVersion = TRAINING_SET_SCHEMA_VERSION` + Reject Set A v1 test)

**Interfaces:**
- Consumes: `TrainingSetPeriodSemantics.startYearMonth(from:)`
- Produces: `TRAINING_SET_SCHEMA_VERSION == 2`; `DefaultZipExtractor.extract(zipURL:)` accepting 1 regular `.sqlite` or `.db` (lowercased); `TrainingSessionCoordinator.startYearMonth(from:)` delegating to `TrainingSetPeriodSemantics`; all `TrainingSetSQLiteFixture` callers bumped to `2` in lockstep.

- [ ] **Step 1: Add failing V5 & V6-Reject-A tests and update all `TrainingSetSQLiteFixture` callers**

- In `DefaultZipExtractorTests.swift`:
  - Add `extract_validDbZip_andUppercaseDbSqlite_succeed` (`.db`, `.DB`, `.SQLITE`);
  - Add `extract_dbPlusSqlite_throwsUnzipFailed`;
  - Parameterize/clone sidecar test (`:143-160`) to also cover **`.db + sidecar`** throwing `.unzipFailed`.
- In `DefaultTrainingSetDBFactoryTests.swift`, `TrainingSetSQLiteFixtureTests.swift:23`, `DefaultTrainingSetReaderTests.swift`, `HappyPathIntegrationTests.swift:36`: update `expectedSchemaVersion` / default `userVersion` assertions to `TRAINING_SET_SCHEMA_VERSION` (`2`), keeping explicit `userVersion = 1` ONLY in the `.versionMismatch(expected: 2, got: 1)` test.
- In `DownloadAcceptanceRunnerIntegrationTests.swift`: update existing `DownloadAcceptanceRunner.run` test metadata `schemaVersion: TRAINING_SET_SCHEMA_VERSION` and add Reject Set A test feeding a v1 sqlite zip → `.rejected(.trainingSet(.versionMismatch(expected: 2, got: 1)))`.

- [ ] **Step 2: Run targeted tests to verify V5/V6 failures**

Run: `swift test --package-path ios/Contracts --filter 'DefaultZipExtractorTests|DefaultTrainingSetDBFactoryTests|TrainingSetSQLiteFixtureTests|DownloadAcceptanceRunnerIntegrationTests'`
Expected: FAIL on `.db` / `.db + sidecar` / v2 version checks.

- [ ] **Step 3: Implement Zip relaxation, schema `2`, coordinator `startYearMonth` & fixture `userVersion = 2`**

- `DefaultZipExtractor.swift:13-37` & `ZipExtracting.swift`: accept `entry.type == .file` with `entry.path.lowercased()` ending in `.sqlite` or `.db`; keep strict single-file shape.
- `DownloadAcceptanceRunner.swift:14`: `public let TRAINING_SET_SCHEMA_VERSION = 2`.
- `TrainingSessionCoordinator.swift:1364`: `expectedSchemaVersion: TRAINING_SET_SCHEMA_VERSION`; remove stale literal-1 comment.
- `TrainingSessionCoordinator.swift:1405-1411`: delegate `startYearMonth(from:)` to `TrainingSetPeriodSemantics.startYearMonth(from:)`.
- `DebugTrainingSetWriter.swift:4`: update comment (`user_version=2`).
- `TrainingSetSQLiteFixture.swift:12`: change `var userVersion: Int = 2`. (Also verify no stale `expectedSchemaVersion: 1` remains anywhere in `DefaultTrainingSetReaderTests.swift` / `HappyPathIntegrationTests.swift` / `PreviewTrainingSetReaderTests.swift` where paired with v2 fixtures.)

- [ ] **Step 4: Run full host Swift test suite to verify green intermediate commit and commit**

Run: `swift test --package-path ios/Contracts`
Expected: PASS (100% green across all targets).

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/DownloadAcceptance/ZipExtracting.swift ios/Contracts/Sources/KlineTrainerContracts/DownloadAcceptance/DownloadAcceptanceRunner.swift ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator.swift ios/Contracts/Sources/KlineTrainerPersistence/DefaultZipExtractor.swift ios/Contracts/Sources/KlineTrainerPersistence/DebugFixtures/DebugTrainingSetWriter.swift ios/Contracts/Tests/KlineTrainerPersistenceTests/DefaultZipExtractorTests.swift ios/Contracts/Tests/KlineTrainerPersistenceTests/TrainingSetSQLiteFixture.swift ios/Contracts/Tests/KlineTrainerPersistenceTests/TrainingSetSQLiteFixtureTests.swift ios/Contracts/Tests/KlineTrainerPersistenceTests/DefaultTrainingSetDBFactoryTests.swift ios/Contracts/Tests/KlineTrainerPersistenceTests/DefaultTrainingSetReaderTests.swift ios/Contracts/Tests/KlineTrainerPersistenceTests/HappyPathIntegrationTests.swift ios/Contracts/Tests/KlineTrainerPersistenceTests/DownloadAcceptanceRunnerIntegrationTests.swift
git commit -m "feat(persistence): accept .db zips and upgrade schema version to 2 with caller fixtures"
```

---

### Task 3: Atomic Dual Reader Cutover, `DebugFixtureData` Calendar & All Reader-Consuming Fixtures

*(Readers, `DebugFixtureData`, and every test fixture that goes through `DefaultTrainingSetReader` or `PreviewTrainingSetReader` migrate atomically in this task so no intermediate commit breaks `AppContainerDebugSeedTests`, `DownloadAcceptanceRunnerIntegrationTests`, or coordinator tests.)*

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerPersistence/DefaultTrainingSetReader.swift:62-193`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/PreviewFakes/PreviewTrainingSetReader.swift:56-140`
- Modify: `ios/Contracts/Sources/KlineTrainerPersistence/DebugFixtures/DebugFixtureData.swift:48-192`
- Modify Test Support & Tests:
  - `ios/Contracts/Tests/KlineTrainerPersistenceTests/TrainingSetSQLiteFixture.swift:19-22` (update default `candles` to `[(Period.m3, ...), (.daily, [(..., nil, 1)])]` with valid v2 calendar `endGIdx` matching `.m3`)
  - `ios/Contracts/Tests/KlineTrainerPersistenceTests/DefaultTrainingSetReaderTests.swift`
  - `ios/Contracts/Tests/KlineTrainerContractsTests/PreviewTrainingSetReaderTests.swift`
  - `ios/Contracts/Tests/KlineTrainerPersistenceTests/HappyPathIntegrationTests.swift:17-24`
  - `ios/Contracts/Tests/KlineTrainerPersistenceTests/DebugFixtureDataTests.swift`
  - `ios/Contracts/Tests/KlineTrainerPersistenceTests/AppContainerDebugSeedTests.swift`
  - `ios/Contracts/Tests/KlineTrainerPersistenceTests/DownloadAcceptanceRunnerIntegrationTests.swift:119-175`
  - `ios/Contracts/Tests/KlineTrainerContractsTests/TrainingSessionPersistenceTests.swift:11-41` & any remaining v1-index fixtures in downstream coordinator/router test files (`PersistenceIntegrationFixtures.swift`, `AppRouterTests.swift`, `CoordinatorReplayPersistenceTests.swift`, `ReviewPersistenceTests.swift`, `TrainingSessionCoordinatorConstructionTests.swift`, `TrainingSessionCoordinatorTests.swift`, `TrainingSessionStartTickIntegrationTests.swift`, `CoordinatorCapitalIntegrationTests.swift`, `CoordinatorDefaultStylePersistTests.swift`, `CoordinatorLossyPreserveTests.swift`, `P2HappyPathIntegrationTests.swift`)

**Interfaces:**
- Consumes: `TrainingSetPeriodSemantics.validateAllCandles`, `.derivedEndGlobalIndex`, `.startYearMonth`
- Produces: Both readers enforcing v2 rules (SQL `ORDER BY period, end_global_index, datetime`, **`lastEnd` removed from row loop**); calendar-valid A-share `DebugFixtureData`; all persistence/coordinator fixtures aligned to v2; V1–V4, V6 Reject B / 6-stage integration, and `DebugFixtureData` full-load smoke tests.

- [ ] **Step 1: Add failing V1–V4, V6 Reject B / 6-stage, and `DebugFixtureData` calendar/smoke tests & migrate fixtures**

- **Reader Tests (`DefaultTrainingSetReaderTests` & `PreviewTrainingSetReaderTests`):**
  - Update existing valid v1-era candle fixtures to v2 (`.m3` contiguous `0...n`; non-`.m3` `globalIndex: nil`, close-labelled `m15`/`m60`, calendar `periodEnd`-derived `endGlobalIndex`). Retain `PreviewTrainingSetReaderTests.swift:180` OHLC order test & update `:234` comment.
  - Add V1 (non-`.m3` `globalIndex != nil` → `.dbCorrupted`), V2 (Reject B `user_version=2` + old `15m`/`60m` formula, shrunken `endGlobalIndex`, cross-border 0 mislabel, weekly hole misplacement, duplicate calendar bucket `01-01`/`01-02` → `.dbCorrupted`), V3 (valid non-grid close label & pure pre-axis close label PASS; in-window gap & post-axis fail), V4 (`PreviewTrainingSetReader` unsorted/duplicate non-`.m3` `datetime`; `DefaultTrainingSetReader` reverse SQLite insert order with tied `end_global_index == 0` returns ascending `datetime` — add note/check confirming removing `datetime` from SQL `ORDER BY` makes this test FAIL).
- **`DownloadAcceptanceRunnerIntegrationTests.swift`:**
  - Upgrade `verifierValidCandles` (`:119-139`) to calendar-valid 6-period v2 candles (`Asia/Shanghai` trading days before `startDT` + after `startDT`, `monthly` with pre-axis `0` ties and `>= 8` after, `before >= 30` across periods);
  - Verify **Reject Set B** across its 3 real reachable layers:
    1. Real `DefaultTrainingSetDBFactory.openAndVerify(expectedSchemaVersion: 2)` ACCEPTS Reject Set B (`user_version = 2` + stale `15m`/`60m` index);
    2. Real `DefaultTrainingSetReader.loadAllCandles()` REJECTS Reject Set B with `.persistence(.dbCorrupted)`;
    3. Real `DownloadAcceptanceRunner.run` (with real `DefaultTrainingSetDataVerifier`) returns `.rejected(.persistence(.dbCorrupted))` and leaves cache empty (never stored);
  - Add **Full 6-stage v2 zip → `startNewNormalSession`** integration test using real `DefaultTrainingSetDataVerifier`, `DefaultFileSystemCacheManager`, and `TrainingSessionCoordinator.startNewNormalSession()`.
- **`DebugFixtureDataTests.swift`:**
  - Replace non-`.m3` `endGlobalIndex > prevEnd` at `:118-135` (`fullLoadFixture_invariantsStillHold`) with v2 checks (`TrainingSetPeriodSemantics.validateAllCandles` equivalence / `endGlobalIndex <= maxM3End`, `weekly`/`monthly` pre-axis `0`-bucket history >= 80, `.m60`/`.daily` >= 240, **preserving** trailing `rows.last!.endGlobalIndex == maxM3End` and `:138-160` MA66/BOLL/MACD finite checks);
  - Update `fullLoadBeforeAfterStructure` (`:175-190`): retain exact `.m3 == 19_200`, `.m15 == 3_840`, `.m60 == 960`, `.daily == 240`, `meta.startDatetime == m3[12_000].datetime`, and `m3[11_999].datetime < meta.startDatetime`, while updating `.weekly` and `.monthly` assertions from legacy exact pseudo-span counts (`120`/`80`) to real-calendar full-load lower bounds (`total(.weekly) >= 80`, `total(.monthly) >= 80` with pre-axis `0`-bucket history and `rows.last!.endGlobalIndex == 19_199`);
  - Verify 80 `m3`/day weekday-only schedule, `startYear`/`startMonth == TrainingSetPeriodSemantics.startYearMonth(from: seed.meta.startDatetime)`, and full-load `DebugTrainingSetWriter.write` → `openAndVerify(2)` → `loadAllCandles()` → `startNewNormalSession` smoke test.
- Migrate `TrainingSetSQLiteFixture.swift:19-22`, `HappyPathIntegrationTests.swift:17-24`, `TrainingSessionPersistenceTests.swift:11-41`, and any local reader-fed fixtures in downstream tests.

- [ ] **Step 2: Run affected tests to confirm failures before cutover**

Run: `swift test --package-path ios/Contracts --filter 'DefaultTrainingSetReaderTests|PreviewTrainingSetReaderTests|DebugFixtureDataTests|DownloadAcceptanceRunnerIntegrationTests|HappyPathIntegrationTests'`
Expected: FAIL (`lastEnd <= prev`, missing calendar generation, missing `validateAllCandles`).

- [ ] **Step 3: Implement Dual Reader cutover & `DebugFixtureData` A-share calendar**

- **`DefaultTrainingSetReader.swift`**:
  - `:67`: SQL `ORDER BY period, end_global_index, datetime`.
  - **`:85-93`: EXPLICITLY DELETE `var lastEnd: [Period: Int] = [:]` and `if let prev = lastEnd[period], r.endGlobalIndex <= prev { throw AppError.persistence(.dbCorrupted) }` / `lastEnd[period] = r.endGlobalIndex`**, while **preserving** SQL `typeof()` (`:36-58`), `KLineRow.fetchAll` throwing decode, and `guard let period = Period(rawValue: r.period) else { throw AppError.persistence(.dbCorrupted) }`.
  - `:135-191`: replace body after building `result` with `try TrainingSetPeriodSemantics.validateAllCandles(result)`.
  - `:80, :146`: clean obsolete "per-period strictly increasing" comments.
- **`PreviewTrainingSetReader.swift`**:
  - `:58-139`: replace `validateCandles` body with `try TrainingSetPeriodSemantics.validateAllCandles(data)` (retaining all OHLC/numeric/order/boundary checks), clean `:59` comment.
- **`DebugFixtureData.swift`**:
  - Generate `m3` on real `Asia/Shanghai` weekdays (80 `m3`/day: `09:33..11:30` + `13:03..15:00`, skipping Sat/Sun);
  - Generate close-labelled `m15`/`m60` and calendar `daily`/`weekly`/`monthly` (`00:00` Shanghai) with `TrainingSetPeriodSemantics.derivedEndGlobalIndex`;
  - Prepend pre-axis `0`-bucket calendar history for `weekly` and `monthly` so full-load `19,200` maintains `weekly >= 80` and `monthly >= 80` (with `.m60`/`.daily >= 240`), reusing `FixtureIndicatorMath`;
  - Compute `records` `startYear`/`startMonth` via `TrainingSetPeriodSemantics.startYearMonth(from: meta.startDatetime)`.

- [ ] **Step 4: Run full host Swift test suite and commit**

Run: `swift test --package-path ios/Contracts`
Expected: PASS (100% green across both `KlineTrainerContractsTests` and `KlineTrainerPersistenceTests`).

```bash
git add ios/Contracts/Sources/KlineTrainerPersistence/DefaultTrainingSetReader.swift ios/Contracts/Sources/KlineTrainerContracts/PreviewFakes/PreviewTrainingSetReader.swift ios/Contracts/Sources/KlineTrainerPersistence/DebugFixtures/DebugFixtureData.swift ios/Contracts/Tests/
git commit -m "feat(readers,fixtures): enforce v2 semantics across dual readers, DebugFixtureData, and all reader-fed test fixtures"
```

---

### Task 4: Coordinator `loadAllCandles()` Eviction & Physical Disk `app.sqlite` Red-Line

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator.swift:269-292,309-332,494-527,574-603,898-907`
- Test (In-Memory V7): `ios/Contracts/Tests/KlineTrainerContractsTests/TrainingSessionPersistenceTests.swift`
- Create Test (Physical Disk Red-Line V7): `ios/Contracts/Tests/KlineTrainerPersistenceTests/CoordinatorDiskEvictionRedlineTests.swift`

**Interfaces:**
- Consumes: `AppDatabase`, `DefaultFileSystemCacheManager`, `DefaultTrainingSetDBFactory`, `TrainingSessionCoordinator`
- Produces: Narrow `catch where isCorruptTrainingSet(error)` around all 5 `loadAllCandles()` blocks closing `reader`, evicting bad training-set file, clearing orphan pending/replay slot where required, never touching physical `app.sqlite`.

- [ ] **Step 1: Write failing in-memory V7 suite + physical on-disk `app.sqlite` red-line tests**

- In `TrainingSessionPersistenceTests.swift`: add all 5 eviction tests feeding Reject Set B (`loadAllCandles()` throws `.dbCorrupted` while `openReader` succeeds):
  1. `startNewNormalSession_evictsBadLoadAllCandlesAndFallsBackToHealthySecondCandidate` (deterministic bad-first → evicts bad, starts healthy second);
  2. `startNewNormalSession_allCandidatesBadOnLoadAllCandles_throwsFileNotFoundAndEmptiesCache`;
  3. `resumePending_badLoadAllCandles_evictsCacheClearsPendingReturnsNil`;
  4. `buildReviewEngine_badLoadAllCandles_evictsCacheThrowsDbCorruptedKeepsRecord`;
  5. `replay_badLoadAllCandles_evictsCacheThrowsDbCorruptedKeepsRecord`;
  6. `resumePendingReplay_badLoadAllCandles_evictsCacheClearsReplayReturnsNil`.
- In `CoordinatorDiskEvictionRedlineTests.swift`: use real temp on-disk `app.sqlite` + real `DefaultFileSystemCacheManager` on temp disk directory + real healthy v2 sqlite written via `TrainingSetSQLiteFixture`, seeding a real `records` row (known `id` and `stockCode`) and real `pending_training` row:
  1. First prove the healthy on-disk path succeeds (`resumePending()` returns non-nil engine, and `review(recordId:)` returns non-nil engine);
  2. Case 1 (`pending_training.position_data`): overwrite `position_data` directly in on-disk `app.sqlite` with **valid Base64 encoding invalid `PositionManager` JSON** (`Data("{not-json".utf8).base64EncodedString()`, passing `PendingTrainingRepositoryImpl.loadPending` `:38-41` and `loadAllCandles()`, failing at `decodePosition`) → assert `resumePending()` throws `.persistence(.dbCorrupted)`, healthy cached training-set file STILL exists on disk (`FileManager.default.fileExists`), AND closing + re-opening physical `app.sqlite` reads back the exact preserved original `records` row (`id` & `stockCode`, proving `app.sqlite` was not deleted/recreated empty);
  3. Case 2 (`records.profit`): tamper `records.profit` in on-disk `app.sqlite` → assert `review(recordId:)` throws `.persistence(.dbCorrupted)`, healthy cached training-set file STILL exists on disk, AND closing + re-opening `app.sqlite` reads back the preserved `records` row (`id` & `stockCode`).

- [ ] **Step 2: Run coordinator V7 & disk red-line tests to confirm failures**

Run: `swift test --package-path ios/Contracts --filter 'TrainingSessionPersistenceTests|CoordinatorDiskEvictionRedlineTests'`
Expected: FAIL (5 `loadAllCandles()` blocks do not catch & evict yet).

- [ ] **Step 3: Implement narrow `isCorruptTrainingSet` eviction across all 5 sites**

In `TrainingSessionCoordinator.swift`:
- `:269-292` (`startNewNormalSession`): include `loadAllCandles()` / `loadMeta()` / `maxTick(from:)` inside candidate loop's `do/catch where isCorruptTrainingSet(error)` (before `TrainingEngine.make`): close `reader`, `try? cache.delete(file)`, retry next candidate; exhausted throws `.trainingSet(.fileNotFound)`. Non-training-set or `TrainingEngine.make` errors close reader and rethrow without deleting training set.
- `:309-316` (`resumePending`): wrap `loadAllCandles()` + `maxTick(from:)` BEFORE `decodePosition`/`normalizedUniqueIds` in narrow `do/catch where isCorruptTrainingSet(error)` → `reader.close()`, `try? cache.delete(file)`, `try pendingRepo.clearPending()`, `return nil`.
- `:497-515` (`buildReviewEngine`): wrap `loadAllCandles()` + `loadMeta()` BEFORE `clearWorking`/`TrainingEngine.make`/`ReviewLedger.state` → `reader.close()`, `try? cache.delete(file)`, throw `AppError.persistence(.dbCorrupted)`.
- `:575-579` (`replay`): wrap `loadAllCandles()` + `loadMeta()` + `maxTick(from:)` BEFORE `TrainingEngine.make` → `reader.close()`, `try? cache.delete(file)`, throw `AppError.persistence(.dbCorrupted)`.
- `:900-906` (`resumePendingReplay`): catch `isCorruptTrainingSet(error)` on existing `loadAllCandles()`/`maxTick(from:)` block BEFORE `:928 normalizedUniqueIds` → `reader.close()`, `try? cache.delete(file)`, `try pendingReplayRepo.clearReplay()`, `return nil`.

- [ ] **Step 4: Run full host Swift test suite and commit**

Run: `swift test --package-path ios/Contracts`
Expected: PASS.

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator.swift ios/Contracts/Tests/KlineTrainerContractsTests/TrainingSessionPersistenceTests.swift ios/Contracts/Tests/KlineTrainerPersistenceTests/CoordinatorDiskEvictionRedlineTests.swift
git commit -m "feat(coordinator): evict corrupt training sets on loadAllCandles with physical disk isolation red-lines"
```

---

### Task 5: Render, Partial Synthesis, Markers & V8 Named Swift Testing Pixel Suite

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/PartialAggregateCandle.swift:19-43`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/RenderStateBuilder.swift` (`make`, `visibleCandleRange`, `makeViewport`, `offsetBounds(engine:...)`, `effectiveCurrentCandleIndex`, `currentCandleIndex` — NEVER touch `:80-163`)
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/KLineRenderState.swift:14-60`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/MarkersLayout.swift:19-47`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/KLineView+Markers.swift:13-54`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/KLineView.swift:143-144` (2 lines ONLY)
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingEngine.swift:1016-1025,1110-1113,1731-1745`
- Modify Host Tests: `PartialAggregateCandleTests.swift`, `RenderStateBuilderTests.swift`, `MarkersLayoutTests.swift`, `TrainingEngineCoreTests.swift:182`, `TrainingEngineInteractionTests.swift:198-199`
- Create UIKit Swift Testing Suite: `ios/Contracts/Tests/KlineTrainerContractsTests/Render/KLineViewMarkerResolutionPixelTests.swift` (leave `NodeDragPixelEvidenceTests.swift:173-185` untouched)
- Sync Catalyst Baselines Atomically (SAME commit so `.github/scripts/catalyst-gate.test.sh` stays green): `.github/scripts/catalyst-uikit-baseline.txt`, `.github/scripts/fixtures/pass-main-current.log`, `.github/scripts/fixtures/all-passed.tests.json`, `.github/scripts/catalyst-total-baseline.txt` (if delta > ±30), `.github/scripts/catalyst-gate.test.sh:620-628`

**Interfaces:**
- Consumes: `TrainingSetPeriodSemantics.isCloseLabelled`, `.coverageEnd`, `.candleHasStarted`, `.resolveCandidate`, `.resolveCandidateAndCoverage`
- Produces:
  - `PartialAggregateCandle.synthesize(original: KLineCandle, previousCandle: KLineCandle? = nil, m3: [KLineCandle], tick: Int) -> KLineCandle`
  - `public struct ResolvedMarker: Equatable, Sendable { public let candleIndex: Int; public let direction: TradeDirection }` + `public let resolvedMarkers: [ResolvedMarker]?` on `KLineRenderState` (`init(..., resolvedMarkers: [ResolvedMarker]? = nil)`, no inline `= nil` on property)
  - `MarkersLayout.findCandleIndex(for:in:m3:)`, `.markerPlacements(mapper:markers:candles:m3:)`, `.resolvedPlacements(mapper:resolvedMarkers:candles:)`
  - `RenderStateBuilder.effectiveCurrentCandleIndex(candles:tick:m3:) -> Int?` + `m3: [KLineCandle]? = nil` on `makeViewport`, `visibleCandleRange`, `currentCandleIndex`
  - `KLineView.drawMarkers(..., resolvedMarkers: [ResolvedMarker]? = nil, candles:)`

- [ ] **Step 1: Migrate render/synthesis/engine fixtures & write failing host + 4 named Swift Testing UIKit V8 `@Test` cases**

1. Update direct fixtures (no assertion weakening): `PartialAggregateCandleTests.swift` (close-labelled `datetime = m3[end].datetime` & `previousCandle:`, keeping `malformedAggregateDatetimeClampsNoTrap` asserting `s.datetime == 5 * 180`), `RenderStateBuilderTests.swift` (`:837-870`, `:933`, `:966`, `:1295-1312`), `TrainingEngineCoreTests.swift:182`, `TrainingEngineInteractionTests.swift:198-199`.
2. Add failing host V8 tests:
   - `PartialAggregateCandleTests`: `15m`/`60m` cross-lunch/cross-day constituents, clamped pre-axis predecessor doesn't drop `m3[0]`, in-progress → finished `datetime` continuity, inconsistent close label or `rawStart > tick` fail-closes to `m3[tick].datetime`.
   - `RenderStateBuilderTests` & `MarkersLayoutTests`: `999002.SZ` `monthly [0,0,17,23]` at `tick == 0` renders `2026-03` (idx `2`) and `armPanelForDrawing` snapshot equals `0..<3`; deleted-week hole keeps `make` at `w0` without synthesizing future `w1`; unstarted panel returns `effectiveCurrentCandleIndex == nil` / `.empty` / `0..<0` and `applyPinch` safely no-ops without NaN/Inf.
3. Create `ios/Contracts/Tests/KlineTrainerContractsTests/Render/KLineViewMarkerResolutionPixelTests.swift` wrapped in `#if canImport(UIKit)` using **Swift Testing** (`import Testing`, `@Suite`, **4 explicit `@Test` names** so `uikit-expected-tests.py` & `.xcresult` discover/track each one; note host `swift test` skips `#if canImport(UIKit)` and Task 8 Catalyst compiles, executes, baselines, and red-proofs all 4):
   - `@Test("V8-1: tick==0 monthly [0,0,17,23] draws globalTick 0 marker on 2026-03 not 2026-01 via KLineView.draw")`
   - `@Test("V8-2: Review mode hides globalTick 5 marker at tick 3 and draws it at tick 5 via KLineView.draw")`
   - `@Test("V8-3: Weekly hole visible w1 keeps valid buy red dot when gap sell marker is ordered last")`
   - `@Test("V8-4: Weekly hole visible w1 with only gap sell marker (resolvedMarkers == []) draws no dot while nil fallback draws green dot")`

- [ ] **Step 2: Run host render/synthesis tests to confirm failures**

Run: `swift test --package-path ios/Contracts --filter 'PartialAggregateCandleTests|RenderStateBuilderTests|MarkersLayoutTests|TrainingEngineCoreTests|TrainingEngineInteractionTests'`
Expected: FAIL.

- [ ] **Step 3: Implement Task 5 production code**

- `PartialAggregateCandle.swift:19-43`: Spec §4.5.1 `isCloseLabelled`, `previousCandle`, `isConsistentCloseLabel`, fail-closed `m3[tick...tick]`.
- `KLineRenderState.swift`: `ResolvedMarker` struct + `public let resolvedMarkers: [ResolvedMarker]?` + `init` arg `resolvedMarkers: [ResolvedMarker]? = nil`.
- `MarkersLayout.swift`: `m3:` parameter on `findCandleIndex` / `markerPlacements` + `resolvedPlacements`.
- `RenderStateBuilder.swift` (ONLY `make`, `visibleCandleRange`, `makeViewport`, `offsetBounds(engine:...)`, `effectiveCurrentCandleIndex`, `currentCandleIndex` — zero touches in `:80-163`): implement Spec §4.5.1 + §4.5.3 `resolvedMarkers` with `marker.globalTick <= tick` and `slice.indices.contains(idx)`.
- `KLineView+Markers.swift:13-54`: defaulted `resolvedMarkers: [ResolvedMarker]? = nil`, `guard !candles.isEmpty else { return }`, `resolvedMarkers != nil` early return if empty (NEVER fallback when `[]`), fallback to `markerPlacements` only when `resolvedMarkers == nil`.
- `KLineView.swift:143-144`: pass `resolvedMarkers: renderState.resolvedMarkers`.
- `TrainingEngine.swift`: `:1016-1025` (`applyPinch` unstarted-panel & step guard), `:1110-1113` (`armPanelForDrawing` passes `m3: allCandles[.m3]`), `:1731-1745` (`previewCandles()` v2).

- [ ] **Step 4: Run Host tests, Catalyst Red-Proof & Baseline Sync (`set -o pipefail`), and Commit**

1. Host Swift tests: `swift test --package-path ios/Contracts` → PASS.
2. Regenerate UIKit baseline list and verify all 4 named `@Test` cases (`V8-1`..`V8-4`) appear verbatim:
   `python3 .github/scripts/uikit-expected-tests.py > .github/scripts/catalyst-uikit-baseline.txt`
   `grep -E 'V8-[1-4]:' .github/scripts/catalyst-uikit-baseline.txt` (4 matches).
3. Run Catalyst TDD Red-Proof (temporarily confirm bypassing week-hole `candleHasStarted` fails `V8-3`/`V8-4`, and treating `resolvedMarkers == []` as `nil` fallback fails `V8-4`, then restore clean implementation).
4. Run clean Catalyst test build with `set -o pipefail` (exit `0` required):
   ```bash
   (cd ios/Contracts && set -o pipefail && xcodebuild test \
     -scheme KlineTrainerContracts-Package \
     -destination 'platform=macOS,variant=Mac Catalyst' \
     -only-testing:KlineTrainerContractsTests \
     -derivedDataPath /tmp/derived \
     -resultBundlePath /tmp/catalyst.xcresult 2>&1 | tee /tmp/catalyst-build.log)
   ```
5. Verify structured `.xcresult` output (`bash .github/scripts/catalyst-result-tests.sh /tmp/catalyst.xcresult`) lists all 4 `V8-1`..`V8-4` cases as passed; refresh live fixtures `.github/scripts/fixtures/pass-main-current.log` (verbatim trim), `.github/scripts/fixtures/all-passed.tests.json`, `.github/scripts/catalyst-total-baseline.txt` (if > ±30), and `.github/scripts/catalyst-gate.test.sh:620-628`; run BOTH `bash .github/scripts/catalyst-gate.test.sh` and `bash .github/scripts/catalyst-gate.sh /tmp/catalyst-build.log` (both exit `0`).

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/Render/ ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingEngine.swift ios/Contracts/Tests/KlineTrainerContractsTests/ .github/scripts/catalyst-uikit-baseline.txt .github/scripts/catalyst-total-baseline.txt .github/scripts/catalyst-gate.test.sh .github/scripts/fixtures/pass-main-current.log .github/scripts/fixtures/all-passed.tests.json
git commit -m "feat(render): align partial synthesis, RenderStateBuilder, markers, UIKit V8 tests, and Catalyst baseline"
```

---

### Task 6: `PanLinkage` Coverage-End Alignment & Engine Linkage

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/ChartEngine/PanLinkage.swift:1-50`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingEngine.swift:802-814`
- Rebuild Tests: `ios/Contracts/Tests/KlineTrainerContractsTests/PanLinkageTests.swift`
- Modify Tests: `ios/Contracts/Tests/KlineTrainerContractsTests/TrainingEnginePanLinkageTests.swift:104-135`, `TrainingEngineDrawingSessionTests.swift:611-618,639-646` (only those two `PanLinkage` calls, original equalities intact)

**Interfaces:**
- Consumes: `TrainingSetPeriodSemantics.coverageEnd`, `RenderStateBuilder.effectiveCurrentCandleIndex`
- Produces: `PanLinkage.rightEdgeCoverageEnd(offset:candles:m3:rawVisible:bounds:tick:) -> Int64?`, `PanLinkage.followerOffset(targetCoverageEnd:candles:m3:rawVisible:bounds:tick:) -> CGFloat`, `TrainingEngine.propagateLinkage` no-op on `nil`.

- [ ] **Step 1: Rebuild `PanLinkageTests`, update `TrainingEnginePanLinkageTests` & `TrainingEngineDrawingSessionTests`, and add V9 tests**

- `PanLinkageTests.swift`: rebuild fixtures on 0-based `.m3` (`datetime = Int64(i) * 180`, `globalIndex = i`, `endGlobalIndex = i`) and genuine coarse periods (`.m15`/`.m60` close-labelled with `globalIndex = nil`; `.daily`/`.weekly`/`.monthly` calendar-aligned), preserving round-trip precision, non-zero displacement, cross-period direction & tolerance criteria; update `emptyDegenerate` (`:98-100`) to assert `rightEdgeCoverageEnd == nil` and `followerOffset == 0`. Add V9 tests for `0`-bucket ties round-trip, old-history cross-period linkage, `15m -> 60m` `>=` non-aligned boundary, out-of-range clamp, legal pre-axis `0` ties, and pre-hole `w0`.
- `TrainingEnginePanLinkageTests.swift:104-135`: update `makeCrossEngine` `.m15` `datetime = all[.m3]![end].datetime` and `globalIndex = nil`, preserving `#expect(e.lowerPanel.offset > 0)` & `#expect(e.lowerPanel.offset < e.upperPanel.offset)` and `loCov >= upCov && loCov - upCov <= 5 * 180`. ALSO add an engine integration test where leader (`period == .daily`, pre-axis history > 0 so `effectiveCurrentCandleIndex == nil`) has **BOTH** `e.recordRenderBounds(Self.bounds, panel: .upper)` AND `e.recordRenderBounds(Self.bounds, panel: .lower)` registered, verify lower has scroll space (`offsetBounds(...).maxOffset > 0`) and `PanLinkage.followerOffset(targetCoverageEnd: 0, ...)` *would* return `> 0` (proving epoch-`0` fallback would move follower), then invoke `e.beginPan(panel: .upper)` + `e.applyPanOffset(deltaPixels: ..., renderBounds: Self.bounds, panel: .upper)` and assert `e.lowerPanel.offset` stays unchanged and finite.
- `TrainingEngineDrawingSessionTests.swift:611-618, 639-646` (keep non-throwing test signatures at `:593, :623` unchanged): unwrap via `guard let upperCov = PanLinkage.rightEdgeCoverageEnd(...), let lowerCov = PanLinkage.rightEdgeCoverageEnd(...) else { Issue.record("expected non-nil coverageEnd"); return }` before `#expect(upperCov == lowerCov)` (prevents `nil == nil` false green; zero other edits).

- [ ] **Step 2: Run linkage tests to verify fail**

Run: `swift test --package-path ios/Contracts --filter 'PanLinkageTests|TrainingEnginePanLinkageTests|TrainingEngineDrawingSessionTests'`
Expected: FAIL.

- [ ] **Step 3: Implement `PanLinkage.swift` & `TrainingEngine.propagateLinkage`**

- `PanLinkage.swift`: implement `rightEdgeCoverageEnd(...) -> Int64?` (`nil` on empty candles or `effectiveCurrentCandleIndex == nil`) and `followerOffset(targetCoverageEnd:...)` (`>= targetCoverageEnd`, `min(raw, count - 1)`, `[minOffset, maxOffset]` clamp).
- `TrainingEngine.swift:802-814`: `guard let targetCoverageEnd = PanLinkage.rightEdgeCoverageEnd(..., m3: m3) else { return }`, compute follower offset with `.m3`, apply delta if changed.

- [ ] **Step 4: Run full host Swift suite, sync Catalyst live fixture if total changed, and commit**

Run: `swift test --package-path ios/Contracts` → PASS. Re-run `set -o pipefail` Catalyst `xcodebuild test` + refresh `.github/scripts/fixtures/pass-main-current.log` / `all-passed.tests.json` / `catalyst-total-baseline.txt` / `catalyst-gate.test.sh:620-628` if new Task 6 unit tests alter Catalyst total count, verifying BOTH `bash .github/scripts/catalyst-gate.test.sh` and `bash .github/scripts/catalyst-gate.sh /tmp/catalyst-build.log` exit `0`.

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/ChartEngine/PanLinkage.swift ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingEngine.swift ios/Contracts/Tests/KlineTrainerContractsTests/PanLinkageTests.swift ios/Contracts/Tests/KlineTrainerContractsTests/TrainingEnginePanLinkageTests.swift ios/Contracts/Tests/KlineTrainerContractsTests/TrainingEngineDrawingSessionTests.swift .github/scripts/catalyst-total-baseline.txt .github/scripts/catalyst-gate.test.sh .github/scripts/fixtures/pass-main-current.log .github/scripts/fixtures/all-passed.tests.json
git commit -m "feat(linkage): align PanLinkage on coverageEnd with unstarted-leader engine test and nil safety"
```

---

### Task 7: Cross-End Shared Fixture Integration (`999002.SZ_1774972800.zip`)

**Files:**
- Create: `ios/Contracts/Tests/KlineTrainerPersistenceTests/CrossEndContractFixtureIntegrationTests.swift`
- Read-only Fixture (DO NOT MODIFY): `tests/contract-fixtures/training-set/999002.SZ_1774972800.zip`

**Interfaces:**
- Consumes: `DefaultZipIntegrityVerifier`, `DefaultZipExtractor`, `DefaultTrainingSetDBFactory`, `DefaultTrainingSetReader`, `DefaultFileSystemCacheManager`, `TrainingSessionCoordinator`, `PreviewTrainingSetReader`
- Produces: End-to-end verification closing the backend artifact ↔ App reader seam on the committed `.db`-member v2 zip.

- [ ] **Step 1: Write `CrossEndContractFixtureIntegrationTests.swift`**

- Resolve repo root from `#filePath`, read `tests/contract-fixtures/training-set/999002.SZ_1774972800.zip`, compute IEEE CRC32 dynamically (`crcHex`, never hardcoded).
- Run `DefaultZipIntegrityVerifier.verify` → `DefaultZipExtractor.extract` (assert extracted file ends in `999002.SZ_1774972800.db`) → `DefaultTrainingSetDBFactory.openAndVerify(expectedSchemaVersion: TRAINING_SET_SCHEMA_VERSION)` → `loadMeta()` & `loadAllCandles()` → `DefaultFileSystemCacheManager.store` → `TrainingSessionCoordinator.startNewNormalSession()`.
- Assert `monthly` count with `endGlobalIndex == 0` is `>= 2`; assert exact `endGlobalIndex` vectors matching `tests/contract-fixtures/training-set/README.md` (`3m [0...23]`, `15m [3,5,9,11,15,17,21,23]`, `60m [5,11,17,23]`, `daily [0,5,11,17,23]`, `weekly [0,5]`, `monthly [0,0,17,23]`); assert `meta == ("999002.SZ", "跨端契约样例", 1774972800, 1775059199)`; feed loaded candles into `PreviewTrainingSetReader` and assert `.loadAllCandles()` passes.

- [ ] **Step 2: Run full host Swift test suite and commit**

Run: `swift test --package-path ios/Contracts`
Expected: PASS.

```bash
git add ios/Contracts/Tests/KlineTrainerPersistenceTests/CrossEndContractFixtureIntegrationTests.swift
git commit -m "test(persistence): add end-to-end integration test against Slice 1 shared fixture 999002.SZ"
```

---

### Task 8: `CONTRACT_VERSION` Bump, Tri-Party Guards, Catalyst Baseline Sync & Post-Commit Isolation Audit

*(Version note: targets `"1.16"` against current `origin/main` `"1.15"`; per Spec §5.2, if another PR occupies `"1.16"` before merge, advance `Models.swift`, `backend/qmt_pilot_db.py`, `m01` matrix, and Swift/Python assertions together to `main + 1`.)*

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Models/Models.swift:7` (`"1.16"`)
- Modify: `backend/qmt_pilot_db.py:827` (`"1.16"`)
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/ModelsTests.swift:7-8` & `RenderStateBuilderTests.swift:1238,1260`
- Modify: `ios/Contracts/Tests/KlineTrainerPersistenceTests/M01MatrixSyncGuardTests.swift:52,64-82`
- Modify: `docs/governance/m01-schema-versioning-contract.md:29,31` (+ `"1.15" -> "1.16"` Category A bump entry)
- Modify: `kline_trainer_modules_v1.4.md:146,1882,2239` (remove `_TRANSITION_NOTE`, keep value `2` & `:2302` R03)
- Modify: `backend/tests/test_frozen_contract_texts.py`
- Sync Catalyst Baselines (per real `set -o pipefail` Catalyst run): `.github/scripts/catalyst-uikit-baseline.txt`, `.github/scripts/fixtures/pass-main-current.log`, `.github/scripts/fixtures/all-passed.tests.json`, `.github/scripts/catalyst-total-baseline.txt` (if total > ±30 delta), `.github/scripts/catalyst-gate.test.sh:620-628`

- [ ] **Step 1: Upgrade `backend/tests/test_frozen_contract_texts.py` (Write failing converged guards + self-tests first)**

- Expand Guard ① `_SCOPE_DIRS` to include `REPO_ROOT / "ios"` scanning `.swift` files (skipping `.build/`) + case-insensitive bilingual matching (`严格递增` OR `strictly increasing`) paired with `global_index` / `end_global_index` / `globalIndex` / `endGlobalIndex` on same line or adjacent comment lines (exempting only rewritten dual-clause OR explicit `.m3`-scoped comments). Add self-tests proving Chinese old wording, English `per-period strictly increasing endGlobalIndex`, and Swift `globalIndex` old wording fail while `.m3`/`datetime`/`ticket_index`/lineWidth pass.
- Upgrade Guard ② to tri-party convergence: `modules` 3 refs & `m01` `:31` == DDL version `2` with **0** `_TRANSITION_NOTE` hits; DDL + `generate_training_sets.py` `^SCHEMA_VERSION = 2\b` + executable `^PRAGMA user_version = 2;` with `re.M` anchoring `:370`; `DownloadAcceptanceRunner.swift` `^public let TRAINING_SET_SCHEMA_VERSION = 2\b`; `TrainingSessionCoordinator.swift` `expectedSchemaVersion: TRAINING_SET_SCHEMA_VERSION` and zero `expectedSchemaVersion: 1`. Add self-tests proving executable-only `PRAGMA` rollback or remaining `_TRANSITION_NOTE` fails.

- [ ] **Step 2: Run `pytest backend/tests/test_frozen_contract_texts.py -v` to confirm Red**

Expected: FAIL (`_TRANSITION_NOTE` still present / guard transition checks pending).

- [ ] **Step 3: Apply `"1.16"` bump, remove 4 doc transition notes, and run Host Swift + Backend pytest**

- Bump `CONTRACT_VERSION = "1.16"` in `Models.swift:7`, `backend/qmt_pilot_db.py:827`, `ModelsTests.swift:7-8`, `RenderStateBuilderTests.swift:1238,1260`, `M01MatrixSyncGuardTests.swift:52,64-82`, and `m01-schema-versioning-contract.md` (`:29`, Category A `"1.15"` → `"1.16"` record); remove the 4 `_TRANSITION_NOTE` strings (`m01` `:31` + `modules` `:146, :1882, :2239`).
- Run `swift test --package-path ios/Contracts` and `pytest backend/tests/test_frozen_contract_texts.py backend/tests/test_trainingset_contract_fixture.py backend/tests/test_qmt_pilot_db.py backend/tests/test_training_set_ddl_no_drift.py backend/tests/test_insert_schema_version_guard.py -v` → both MUST PASS 100%.

- [ ] **Step 4: Re-run Mac Catalyst final verification (`set -o pipefail`), sync live baselines if needed, and verify both Catalyst gates**

1. Re-run clean Catalyst test build with `set -o pipefail` (exit `0` required before proceeding):
   ```bash
   (cd ios/Contracts && set -o pipefail && xcodebuild test \
     -scheme KlineTrainerContracts-Package \
     -destination 'platform=macOS,variant=Mac Catalyst' \
     -only-testing:KlineTrainerContractsTests \
     -derivedDataPath /tmp/derived \
     -resultBundlePath /tmp/catalyst.xcresult 2>&1 | tee /tmp/catalyst-build.log)
   ```
2. Verify `uikit-expected-tests.py` matches `.github/scripts/catalyst-uikit-baseline.txt` (still containing `V8-1`..`V8-4`) and `bash .github/scripts/catalyst-result-tests.sh /tmp/catalyst.xcresult` confirms all 4 `V8-1`..`V8-4` cases passed; if total count shifted, sync `.github/scripts/fixtures/pass-main-current.log`, `.github/scripts/fixtures/all-passed.tests.json`, `.github/scripts/catalyst-total-baseline.txt` (if delta > ±30), and `.github/scripts/catalyst-gate.test.sh:620-628`.
3. Verify both gates exit `0`:
   - `bash .github/scripts/catalyst-gate.test.sh`
   - `bash .github/scripts/catalyst-gate.sh /tmp/catalyst-build.log`

- [ ] **Step 5: Run iOS App build gate (`set -o pipefail`)**

```bash
set -o pipefail && xcodebuild build \
  -project ios/KlineTrainer/KlineTrainer.xcodeproj \
  -scheme KlineTrainer \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath /tmp/app-derived \
  CODE_SIGNING_ALLOWED=NO 2>&1 | tee /tmp/app-build.log
```
Verify exit `0`, `grep -F "** BUILD SUCCEEDED **" /tmp/app-build.log`, zero `** BUILD FAILED **`, zero `(^|[[:space:]])error:`.

- [ ] **Step 6: Explicit Stage & Commit, THEN Post-Commit Parallel Isolation Audit**

Stage ONLY the explicit Task 8 file list and commit BEFORE auditing `origin/main..HEAD`:

```bash
git add \
  ios/Contracts/Sources/KlineTrainerContracts/Models/Models.swift \
  backend/qmt_pilot_db.py \
  backend/tests/test_frozen_contract_texts.py \
  ios/Contracts/Tests/KlineTrainerContractsTests/ModelsTests.swift \
  ios/Contracts/Tests/KlineTrainerContractsTests/Render/RenderStateBuilderTests.swift \
  ios/Contracts/Tests/KlineTrainerPersistenceTests/M01MatrixSyncGuardTests.swift \
  docs/governance/m01-schema-versioning-contract.md \
  kline_trainer_modules_v1.4.md \
  .github/scripts/catalyst-uikit-baseline.txt \
  .github/scripts/catalyst-total-baseline.txt \
  .github/scripts/catalyst-gate.test.sh \
  .github/scripts/fixtures/pass-main-current.log \
  .github/scripts/fixtures/all-passed.tests.json
git commit -m "chore(contracts): bump CONTRACT_VERSION to 1.16, upgrade tri-party guards, and sync Catalyst baselines"
```

After commit, verify `git status --short` is clean, then run BOTH isolation audits on the committed branch:
1. `git diff --name-only origin/main..HEAD` → confirm ZERO files under `ios/**/Drawing/*`, `ios/**/UI/Drawing*`, `**/DrawingTypeOverlay.swift`, `docs/runbooks/**`, `backend/rebuild_training_sets.py`, `backend/generate_rebuild_sql.py`, `backend/qmt_fetch*.py`, `backend/qmt_manifest.py`, `backend/qmt_pool.py`, `backend/qmt_fsroot.py`.
2. `git diff -U0 origin/main..HEAD -- ios/Contracts/Sources/KlineTrainerContracts/Render/RenderStateBuilder.swift ios/Contracts/Sources/KlineTrainerContracts/Render/KLineView.swift` → confirm ZERO hunks inside `RenderStateBuilder.swift:80-163` and ZERO hunks outside `:143-144` in `KLineView.swift`.

---

## Independent Plan Review Record (Review Routing)

```text
Review: Plan Review · docs/superpowers/plans/2026-12-02-trainingset-slice2-app-contract.md (987ebd48)
Tier: L2
Reviewer requested: R1-R2 omp / openai-codex / gpt-6.2-sol / medium (codex_sol_medium); R3 fallback omp / opencode-go / glm-5.3 / high (go_glm53)
Runtime observed: R1-R2: provider=openai-codex, model=gpt-6.2-sol, exit=0, stderr=0, stopReason=stop, agent_end; R3: provider=opencode-go, model=glm-5.3, exit=0, stderr=0, stopReason=stop, agent_end (effort not independently emitted in JSONL)
Reason: Cross-module SwiftPM + Python guard + Catalyst/Xcode baseline implementation plan following approved L3 Spec
Outcome: PASS
Rounds: 3 / 3 / 6 (R1 a5cf409a: 8M+2m -> R2 ad9eaa6b: 4M+0m -> R3 987ebd48: 0M+0m+2S)
Failed invocations: 2 (R3 codex_sol_medium: usage_limit_reached; R3 kimi_k31_pro_high: 429 exceeded_current_quota_error)
Fallback / escalation: Fallback across L2 quota pools chatgpt_codex -> kimi_code -> opencode_go (go_glm53)
Budget extensions: none
Unresolved blockers: none
```

**Non-blocking Suggestions recorded from Round 3 (to follow during implementation):**
1. **Task 4 (`CoordinatorDiskEvictionRedlineTests` Case 2):** Use a moderate deterministic tamper delta (e.g., `profit + 1_000`) when corrupting `records.profit` so it exceeds the `1e-4` ledger guard without making `totalCapital + profit` invalid for `TrainingEngine.make`.
2. **Task 5 / 6 / 8 (`catalyst-total-baseline.txt`):** Stage `catalyst-total-baseline.txt` only when refreshed due to total count shifting outside the G7 `±30` delta (if unmodified, `git add` on it is a no-op).
