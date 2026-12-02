# 训练组 ↔ App 契约对齐（切片二 · App 侧）Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Align the iOS/SwiftPM App side (`KlineTrainerContracts`, `KlineTrainerPersistence`, `DebugFixtureData`), cross-end fixture integration, top-level `CONTRACT_VERSION` (`"1.15"` → `"1.16"`), tri-party version/wording guards, and Catalyst/App CI baselines with the Slice 1 v2 training-set contract.

**Architecture:** Extract one shared pure-Swift domain namespace `TrainingSetPeriodSemantics` in `KlineTrainerContracts` (single source of truth for `Asia/Shanghai` calendar `periodEnd`, `derivedEndGlobalIndex`, `coverageEnd`, `candleHasStarted`, and `validateAllCandles`) consumed identically by both readers, partial synthesis, render state resolution, marker placement, pan linkage, and `DebugFixtureData`. Layer schema version gating (`user_version == 2` → `.versionMismatch`) before reader validation (`loadAllCandles()` → `.dbCorrupted`), evict corrupt caches across all 5 `TrainingSessionCoordinator` entry points without touching `app.sqlite`, and pass resolved visible marker indices (`ResolvedMarker`) from `RenderStateBuilder.make` through `KLineView.draw(_:)` into `KLineView+Markers`.

**Tech Stack:** Swift 6.0 (`KlineTrainerContracts` / `KlineTrainerPersistence` SwiftPM), GRDB 6.x, ZIPFoundation 0.9.x, Swift Testing & XCTest, Xcode 16+ (Mac Catalyst & iOS Simulator), Python 3 / pytest.

**Spec:** [docs/superpowers/specs/2026-12-02-trainingset-slice2-app-contract-design.md](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/轨道D/docs/superpowers/specs/2026-12-02-trainingset-slice2-app-contract-design.md)

---

## Global Constraints

- **Parallel Isolation Forbidden Zones:** NEVER modify `ios/**/Drawing/*`, `ios/**/UI/Drawing*`, `**/DrawingTypeOverlay.swift`, `RenderStateBuilder.swift:80-163`, or `KLineView.swift:138-142,149-159` (Track A); `docs/runbooks/**`, `backend/rebuild_training_sets.py`, `backend/generate_rebuild_sql.py` (Track B); `backend/qmt_fetch*.py`, `backend/qmt_manifest.py`, `backend/qmt_pool.py`, `backend/qmt_fsroot.py` (Track C); or any real NAS host / `api` / `scheduler`.
- **Sequencing Gates:** Develop and verify on `feat/trainingset-slice2-app-contract` only. Do NOT merge to `main` before Track B P4-3 merges and NAS v2 switch is confirmed; do NOT restart `api` or `scheduler` before App deployment + user confirmation.
- **Timezone & Weekly Arithmetic:** Always use `TimeZone(identifier: "Asia/Shanghai")!` and `Calendar(identifier: .gregorian)`. Compute weekly Sunday via `pyWeekday = (weekday + 5) % 7; daysToSunday = 6 - pyWeekday`. NEVER use fixed `secondsFromGMT: 8 * 3600` or `yearForWeekOfYear`.
- **Swift 6 Concurrency & Source Compatibility:** `public let resolvedMarkers: [ResolvedMarker]?` on `KLineRenderState` must NOT carry an inline `= nil` property initializer (default value lives in `init(..., resolvedMarkers: [ResolvedMarker]? = nil)` only). Keep `NodeDragPixelEvidenceTests.swift:173-185` untouched.
- **Cross-End Fixture Rule:** Directly load committed `tests/contract-fixtures/training-set/999002.SZ_1774972800.zip` (never recreate/modify it and never hardcode its CRC32).
- **CI Gate Execution Rule (Round 6 Minor #2):** Both `xcodebuild ... | tee ...` commands (Catalyst & iOS App) MUST run with `set -o pipefail` in the same shell and exit `0` before verifying logs or syncing Catalyst fixtures.

## Review Focus

1. **`resolvedMarkers == []` vs `nil` fallback (Round 6 Minor #1):** With `w1` visible and `engine.markers` containing ONLY an out-of-week deleted `.sell` marker (`resolvedMarkers == []`), `RenderStateBuilder.make → KLineView.draw(_:)` must NOT fall back to `MarkersLayout.markerPlacements` (no green dot on `w1`), whereas the same slice with `resolvedMarkers: nil` renders the green `.sell` dot → pinned in **Task 5**.
2. **Pre-axis close-labelled (`15m`/`60m`) candles vs in-window empty gaps:** `i > 0`, `c.datetime < m3[0].datetime`, `endGlobalIndex == 0` (`s == 0`) must PASS validation, while `c.datetime >= m3[0].datetime` in a gap (`s > endGlobalIndex`) must throw `.dbCorrupted` → pinned in **Task 1** & **Task 3**.
3. **Reject Set B cache eviction across `startNewNormalSession`:** When first picked cached file has `user_version = 2` with stale-formula candle indices, `startNewNormalSession` must close the reader, evict that file on `loadAllCandles()` `.dbCorrupted`, and deterministically start on the healthy second candidate without deleting `app.sqlite` → pinned in **Task 4**.
4. **Cross-year weekly `periodEnd` boundary:** A week spanning Dec 29 – Jan 4 where `yearForWeekOfYear` differs from calendar year must resolve Sunday `23:59:59` in `Asia/Shanghai` without off-by-year errors → pinned in **Task 1**.
5. **Unstarted panel (`effectiveCurrentCandleIndex == nil`) in pinch & pan-linkage:** `applyPinch` must no-op without divide-by-zero; `PanLinkage.rightEdgeCoverageEnd` must return `nil` and `propagateLinkage` must no-op without dragging the follower to epoch `0` → pinned in **Task 5** & **Task 6**.

---

## File Structure

- **Create:**
  - `ios/Contracts/Sources/KlineTrainerContracts/Models/TrainingSetPeriodSemantics.swift` — pure semantic helpers + shared `validateAllCandles(_:)`
  - `ios/Contracts/Tests/KlineTrainerContractsTests/TrainingSetPeriodSemanticsTests.swift` — calendar `periodEnd`, `derivedEndGlobalIndex`, `coverageEnd`, `candleHasStarted`, and validator tests
  - `ios/Contracts/Tests/KlineTrainerContractsTests/Render/KLineViewMarkerResolutionPixelTests.swift` — `#if canImport(UIKit)` V8 pixel draw regressions (`tick == 0`, Review `tick == 3/5`, weekly-hole opposite-direction & `[]` vs `nil`)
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
  - Affected Swift tests & fixtures listed in Tasks 2–9 + `.github/scripts/catalyst-uikit-baseline.txt`, `.github/scripts/catalyst-total-baseline.txt`, `.github/scripts/catalyst-gate.test.sh:620-628`, `.github/scripts/fixtures/pass-main-current.log`, `.github/scripts/fixtures/all-passed.tests.json`

---

### Task 1: `TrainingSetPeriodSemantics` Shared Pure Functions & Validator

**Files:**
- Create: `ios/Contracts/Sources/KlineTrainerContracts/Models/TrainingSetPeriodSemantics.swift`
- Test: `ios/Contracts/Tests/KlineTrainerContractsTests/TrainingSetPeriodSemanticsTests.swift`

**Interfaces:**
- Consumes: `Period`, `KLineCandle`, `AppError.persistence(.dbCorrupted)` in `KlineTrainerContracts`
- Produces:
  - `public enum TrainingSetPeriodSemantics` (`Sendable`) with:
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
- `closeLabelledAndTimezone`: `isCloseLabelled` true for `.m3/.m15/.m60`, false for `.daily/.weekly/.monthly`; `shanghaiTimeZone.identifier == "Asia/Shanghai"`; `startYearMonth` across DST-historical dates & midnight boundaries.
- `periodEndCalendarSemantics`:
  - `.m15`/`.m60` returns input `datetime` unchanged;
  - `.daily` returns `23:59:59` of same Asia/Shanghai day;
  - `.weekly` uses `6 - pyWeekday` (`pyWeekday = (weekday + 5) % 7`) returning Sunday `23:59:59`, including cross-year week Dec 29 2025 (Monday) → Jan 4 2026 `23:59:59`, and leap Feb 2024 → Feb 29 23:59:59 / Feb 2026 → Feb 28 23:59:59 for `.monthly`.
- `derivedEndGlobalIndexClampsAndBisects`: hand-written `m3Datetimes` testing pre-axis (`0`), exact boundary (`== upper`), hole skip, and post-axis (`count - 1`).
- `coverageEndZeroBucketStrictlyIncreasingAndAxisOrder`: pre-axis monthly rows at `0` have `coverageEnd == periodEnd` (strictly increasing); axis rows have `coverageEnd == m3[endGlobalIndex].datetime`.
- `candleHasStartedAndResolveCandidate`: `999002.SZ` `monthly [0, 0, 17, 23]` shape at `tick == 0` skips `2026-01` & `2026-02` and selects `2026-03` (index `2`); deleted-week gap `w0`/`w1` returns `candleHasStarted == false` at in-gap tick and `nil` from `resolveCandidateAndCoverage`.
- `validateAllCandlesRules`: verifies pre-axis `15m`/`60m` (`i > 0`, `c.datetime < m3[0].datetime`, `endGlobalIndex == 0`) passes; in-window gap (`c.datetime >= m3[0].datetime`, `s > endGlobalIndex`), `globalIndex != nil` on non-`.m3`, duplicate calendar bucket (`monthly` `01-01` & `01-02`), non-strict `datetime` on `.daily`, and `endGlobalIndex != derived` throw `AppError.persistence(.dbCorrupted)`.

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --package-path ios/Contracts --filter TrainingSetPeriodSemanticsTests`
Expected: FAIL (compile error: `cannot find 'TrainingSetPeriodSemantics' in scope`).

- [ ] **Step 3: Implement `TrainingSetPeriodSemantics.swift`**

Implement Spec §§3 & 4.3 algorithms in `ios/Contracts/Sources/KlineTrainerContracts/Models/TrainingSetPeriodSemantics.swift`:
- `periodEnd`: for close-labelled periods return `datetime`; for opening-side extract year/month/day in `shanghaiCalendar` to `dayStart`, compute `lastDate` (`.daily` = `dayStart`, `.weekly` = `pyWeekday = (weekday + 5) % 7`, `+ (6 - pyWeekday)` days, `.monthly` = `+ (dayCount - 1)` days via `range(of: .day, in: .month, for: dayStart)`), set hour `23`, minute `59`, second `59` in `shanghaiCalendar`.
- `derivedEndGlobalIndex`: assert `!m3Datetimes.isEmpty`, compute `bisectRight = m3Datetimes.partitioningIndex { $0 > periodEnd(...) }`, return `min(max(bisectRight - 1, 0), m3Datetimes.count - 1)`.
- `coverageEnd`, `candleHasStarted`, and generic `resolveCandidateAndCoverage`: follow Spec §3 #5–#6 (`partitioningIndex { coverageEnd(candle: $0, m3: m3) >= tickTime }`, verify `candleHasStarted`, return index if started else `nil` when resolved-with-coverage or handle caller fallback). Provide cleanly documented helper `resolveCandidate(in candles:, m3:, tick:)` returning `(candidateIdx: Int, hasStarted: Bool)` so `RenderStateBuilder` can stop on `w0` (`candidateIdx - 1`) while `MarkersLayout` returns `nil` on unstarted gap!
- `validateAllCandles`: enforce `c.period == period`, finite/positive OHLC + non-negative volume/amount + finite indicators, strict `datetime` increasing across ALL periods, non-negative `endGlobalIndex`, `.m3` invariants (`globalIndex == endGlobalIndex == i`, `.m3` non-empty when any period non-empty), non-`.m3` `globalIndex == nil`, strict `periodEnd` increasing on non-`.m3`, `endGlobalIndex <= m3Max` & `== derivedEndGlobalIndex`, and Spec §4.3 #5 lower bound (`s <= c.endGlobalIndex`, branching opening-side `m3[s].datetime >= c.datetime` vs close-labelled `i == 0 ? 0 : partitioningIndex { $0.datetime > prev.datetime }`).

- [ ] **Step 4: Run tests to verify pass and commit**

Run: `swift test --package-path ios/Contracts --filter TrainingSetPeriodSemanticsTests`
Expected: PASS (all tests green).

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/Models/TrainingSetPeriodSemantics.swift ios/Contracts/Tests/KlineTrainerContractsTests/TrainingSetPeriodSemanticsTests.swift
git commit -m "feat(contracts): add TrainingSetPeriodSemantics single source of truth"
```

---

### Task 2: Zip Extension Relaxation (`.sqlite`/`.db`) & Schema Version `2` Upgrade

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/DownloadAcceptance/ZipExtracting.swift:1-23`
- Modify: `ios/Contracts/Sources/KlineTrainerPersistence/DefaultZipExtractor.swift:13-50`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/DownloadAcceptance/DownloadAcceptanceRunner.swift:12-15`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator.swift:1360-1365,1403-1411`
- Modify: `ios/Contracts/Sources/KlineTrainerPersistence/DebugFixtures/DebugTrainingSetWriter.swift:4-5`
- Test: `ios/Contracts/Tests/KlineTrainerPersistenceTests/DefaultZipExtractorTests.swift`
- Modify Test Support: `ios/Contracts/Tests/KlineTrainerPersistenceTests/TrainingSetSQLiteFixture.swift:10-25`, `TrainingSetSQLiteFixtureTests.swift:23`, `DefaultTrainingSetDBFactoryTests.swift:50-80`

**Interfaces:**
- Consumes: `TrainingSetPeriodSemantics.startYearMonth(from:)`, `TrainingSetSQLiteFixture`
- Produces: `TRAINING_SET_SCHEMA_VERSION == 2`; `DefaultZipExtractor.extract(zipURL:)` accepting 1 regular `.sqlite` or `.db` (lowercased); `TrainingSessionCoordinator.startYearMonth(from:)` delegating to `TrainingSetPeriodSemantics.startYearMonth(from:)`; `TrainingSetSQLiteFixture` defaulting to valid v2 schema + v2 candle rows (`userVersion = 2`, non-`.m3` `gIdx: nil`).

- [ ] **Step 1: Add failing tests for `.db`/`.DB`/`.SQLITE`, reject `.db + .sqlite`, and schema v2 / Reject Set A v1**

In `DefaultZipExtractorTests.swift`, add:
- `extract_validDbZip_andUppercaseDbSqlite_succeed`: `.db`, `.DB`, and `.SQLITE` single regular files succeed and preserve `.db` / uppercase suffix at output `lastPathComponent`;
- `extract_dbPlusSqlite_throwsUnzipFailed`: archive containing both `a.db` and `b.sqlite` throws `AppError.trainingSet(.unzipFailed)`.
In `DefaultTrainingSetDBFactoryTests.swift`:
- Update existing happy-path / non-versionMismatch tests (`:57, :71`, etc.) to `TRAINING_SET_SCHEMA_VERSION` (`2`);
- Add/verify `openAndVerify` rejects explicit `userVersion = 1` with `AppError.trainingSet(.versionMismatch(expected: 2, got: 1))`.
In `TrainingSetSQLiteFixtureTests.swift:23`: assert default `userVersion == 2`.

- [ ] **Step 2: Run targeted tests to verify they fail**

Run: `swift test --package-path ios/Contracts --filter 'DefaultZipExtractorTests|DefaultTrainingSetDBFactoryTests|TrainingSetSQLiteFixtureTests'`
Expected: FAIL on `.db` extraction, v2 version assertions, and v1-against-2 mismatch.

- [ ] **Step 3: Implement Zip relaxation, schema version `2`, coordinator `Asia/Shanghai`, and fixture default bump**

- `DefaultZipExtractor.swift:13-37` & `ZipExtracting.swift`: accept `entry.type == .file` when `entry.path.lowercased().hasSuffix(".sqlite") || entry.path.lowercased().hasSuffix(".db")`; reject 0, ≥2, `.db + .sqlite`, or any other regular file with `AppError.trainingSet(.unzipFailed)`.
- `DownloadAcceptanceRunner.swift:14`: `public let TRAINING_SET_SCHEMA_VERSION = 2`.
- `TrainingSessionCoordinator.swift:1361-1365`: pass `expectedSchemaVersion: TRAINING_SET_SCHEMA_VERSION` and remove obsolete literal-1 E6a-R1 comment.
- `TrainingSessionCoordinator.swift:1405-1411`: delegate `startYearMonth(from:)` to `TrainingSetPeriodSemantics.startYearMonth(from:)` (`Asia/Shanghai`).
- `DebugTrainingSetWriter.swift:4`: update header comment (`user_version=2`).
- `TrainingSetSQLiteFixture.swift:12-22`: default `userVersion = 2` and default `candles` `[(.m3, [(1_700_000_000, 0, 0), (1_700_000_180, 1, 1)]), (.daily, [(1_700_000_000, nil, 1)])]`.

- [ ] **Step 4: Run tests to verify pass and commit**

Run: `swift test --package-path ios/Contracts --filter 'DefaultZipExtractorTests|DefaultTrainingSetDBFactoryTests|TrainingSetSQLiteFixtureTests'`
Expected: PASS.

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/DownloadAcceptance/ZipExtracting.swift ios/Contracts/Sources/KlineTrainerContracts/DownloadAcceptance/DownloadAcceptanceRunner.swift ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator.swift ios/Contracts/Sources/KlineTrainerPersistence/DefaultZipExtractor.swift ios/Contracts/Sources/KlineTrainerPersistence/DebugFixtures/DebugTrainingSetWriter.swift ios/Contracts/Tests/KlineTrainerPersistenceTests/DefaultZipExtractorTests.swift ios/Contracts/Tests/KlineTrainerPersistenceTests/TrainingSetSQLiteFixture.swift ios/Contracts/Tests/KlineTrainerPersistenceTests/TrainingSetSQLiteFixtureTests.swift ios/Contracts/Tests/KlineTrainerPersistenceTests/DefaultTrainingSetDBFactoryTests.swift
git commit -m "feat(persistence): accept .db zips and cut over schema version to 2"
```

---

### Task 3: Dual TrainingSetReader Cutover & Comment Cleanup

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerPersistence/DefaultTrainingSetReader.swift:62-193`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/PreviewFakes/PreviewTrainingSetReader.swift:56-140`
- Test: `ios/Contracts/Tests/KlineTrainerPersistenceTests/DefaultTrainingSetReaderTests.swift`
- Test: `ios/Contracts/Tests/KlineTrainerContractsTests/PreviewTrainingSetReaderTests.swift`

**Interfaces:**
- Consumes: `TrainingSetPeriodSemantics.validateAllCandles(_:)`
- Produces: Both `DefaultTrainingSetReader.loadAllCandles()` and `PreviewTrainingSetReader.loadAllCandles()` enforcing identical 6-rule v2 boundary validation + SQL `ORDER BY period, end_global_index, datetime`; zero stale bilingual "all-period strictly increasing" comments in either reader or its tests.

- [ ] **Step 1: Add failing V1–V4 reader behavior tests across both suites**

Update/add tests in `DefaultTrainingSetReaderTests.swift` and `PreviewTrainingSetReaderTests.swift`:
- **V1**: non-`.m3` with `globalIndex != nil` throws `.dbCorrupted` in both readers; `.m3` duplicate `endGlobalIndex`, `globalIndex != endGlobalIndex`, gap, or non-strict `datetime` throws `.dbCorrupted`.
- **V2**: Reject Set B (`user_version = 2` with stale-formula `15m`/`60m`, shrunken `endGlobalIndex`, cross-border zero mislabel, weekly gap misplacement, duplicate monthly calendar bucket `01-01`/`01-02` at index `1`) throws `.dbCorrupted` in both readers; hand-written `15m`/`60m` close-labelled expectations pass.
- **V3**: Non-grid close-labelled (`m3=[10:24, 10:27, 10:33]`, `prev=10:15`, `c=10:30`, `egi=1`) and pure pre-axis close-labelled (`i > 0`, `c.datetime < m3[0].datetime`, `endGlobalIndex == 0`) PASS; post-axis / gap opening-side and in-window close-labelled empty gap throw `.dbCorrupted`.
- **V4**: `PreviewTrainingSetReader` rejects non-`.m3` unsorted/duplicate `datetime`; `DefaultTrainingSetReader` with reverse SQLite insert order at tied `end_global_index == 0` returns candles sorted ascending by `datetime` (`ORDER BY period, end_global_index, datetime`).
- Migrate existing non-`.m3` valid fixtures in both test files (`globalIndex: nil`, calendar-aligned `datetime` & `endGlobalIndex`) and update `PreviewTrainingSetReaderTests.swift:234` comment to `.m3`-only.

- [ ] **Step 2: Run reader test suites to verify new tests fail**

Run: `swift test --package-path ios/Contracts --filter 'DefaultTrainingSetReaderTests|PreviewTrainingSetReaderTests'`
Expected: FAIL (existing readers reject `0`-bucket ties / skip `validateAllCandles` rules).

- [ ] **Step 3: Implement `DefaultTrainingSetReader` & `PreviewTrainingSetReader` cutover**

- In `DefaultTrainingSetReader.swift:67`: change SQL ordering to `ORDER BY period, end_global_index, datetime`.
- After building `result` in `DefaultTrainingSetReader.swift:133`: replace `:135-191` with `try TrainingSetPeriodSemantics.validateAllCandles(result)`, and rewrite `:80, :146` comments to state `.m3`-only strict increment, `global_index IS NULL` on non-`.m3` (R03), `0`-bucket tying, and derived upper-bound validation without banned wording (`严格递增`+`global_index` / `strictly increasing endGlobalIndex`).
- In `PreviewTrainingSetReader.swift:58-139`: replace `validateCandles` body with `try TrainingSetPeriodSemantics.validateAllCandles(data)` and update `:59` comment.

- [ ] **Step 4: Run reader tests + persistence factory tests and commit**

Run: `swift test --package-path ios/Contracts --filter 'DefaultTrainingSetReaderTests|PreviewTrainingSetReaderTests|TrainingSetPeriodSemanticsTests'`
Expected: PASS.

```bash
git add ios/Contracts/Sources/KlineTrainerPersistence/DefaultTrainingSetReader.swift ios/Contracts/Sources/KlineTrainerContracts/PreviewFakes/PreviewTrainingSetReader.swift ios/Contracts/Tests/KlineTrainerPersistenceTests/DefaultTrainingSetReaderTests.swift ios/Contracts/Tests/KlineTrainerContractsTests/PreviewTrainingSetReaderTests.swift
git commit -m "feat(readers): enforce v2 TrainingSetPeriodSemantics validation and SQL tie-break order"
```

---

### Task 4: Coordinator `loadAllCandles()` Eviction & Persistence Fixture Cutover

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator.swift:269-292,309-332,494-527,574-603,898-907`
- Modify Tests:
  - `ios/Contracts/Tests/KlineTrainerContractsTests/TrainingSessionPersistenceTests.swift:11-45` (plus any local fixtures in the 10 downstream coordinator/router test files that fail v2 `PreviewTrainingSetReader` validation)
- Test: add V7 eviction + red-line tests in `TrainingSessionPersistenceTests.swift`

**Interfaces:**
- Consumes: `TRAINING_SET_SCHEMA_VERSION`, `PreviewTrainingSetReader` v2 rules
- Produces: Narrow-scoped `catch where isCorruptTrainingSet(error)` around all 5 `loadAllCandles()` blocks closing `reader`, evicting bad training-set file via `try? cache.delete(file)`, clearing orphan slot on `resumePending`/`resumePendingReplay`, never touching `app.sqlite`.

- [ ] **Step 1: Update `TrainingSessionPersistenceTests` valid fixtures to v2 & write failing V7 eviction tests**

- In `TrainingSessionPersistenceTests.swift:11-41`: update `validCandles` to non-`.m3` `globalIndex: nil` + close-labelled `.m60` (`datetime = m3[end].datetime`) + calendar-aligned `.daily`, and `cachedFile` `schemaVersion: TRAINING_SET_SCHEMA_VERSION`. Fix any local fixtures in downstream files (`PersistenceIntegrationFixtures.swift`, `AppRouterTests.swift`, `CoordinatorReplayPersistenceTests.swift`, `ReviewPersistenceTests.swift`, `TrainingSessionCoordinatorConstructionTests.swift`, `TrainingSessionCoordinatorTests.swift`, `TrainingSessionStartTickIntegrationTests.swift`, `CoordinatorCapitalIntegrationTests.swift`, `CoordinatorDefaultStylePersistTests.swift`, `CoordinatorLossyPreserveTests.swift`, `HappyPathIntegrationTests.swift`, `P2HappyPathIntegrationTests.swift`).
- Add V7 tests feeding Reject Set B (throws `AppError.persistence(.dbCorrupted)` from `loadAllCandles()` while `openReader` succeeds):
  1. `startNewNormalSession_evictsBadLoadAllCandlesAndFallsBackToHealthySecondCandidate`: deterministic `pickRandom` picks bad file first → bad file evicted from `cache`, succeeds on second healthy file;
  2. `startNewNormalSession_allCandidatesBadOnLoadAllCandles_throwsFileNotFoundAndEmptiesCache`: throws `.trainingSet(.fileNotFound)` with cache empty;
  3. `resumePending_badLoadAllCandles_evictsCacheAndClearsPendingReturningNil`;
  4. `buildReviewEngine_badLoadAllCandles_evictsCacheThrowsDbCorruptedAndKeepsRecord`;
  5. `replay_badLoadAllCandles_evictsCacheThrowsDbCorruptedAndKeepsRecord`;
  6. `resumePendingReplay_badLoadAllCandles_evictsCacheAndClearsReplayReturningNil`;
  7. Red-line tests: `loadAllCandles()` succeeds then `app.sqlite` `positionData` or `ReviewLedger.state` fails decode/terminal check → healthy training-set file is NOT deleted and `app.sqlite` records remain intact.

- [ ] **Step 2: Run coordinator & persistence tests to verify V7 fails**

Run: `swift test --package-path ios/Contracts --filter TrainingSessionPersistenceTests`
Expected: FAIL (eviction on `loadAllCandles()` not yet implemented).

- [ ] **Step 3: Implement narrow `loadAllCandles()` eviction across all 5 entry points**

In `TrainingSessionCoordinator.swift`:
- `:269-292` (`startNewNormalSession`): wrap candidate selection + `openReader` + `loadAllCandles`/`loadMeta`/`maxTick`/`TrainingEngine.make` or fold `openReader` + `loadAllCandles`/`loadMeta`/`maxTick` inside the retry `while attempts > 0` loop: on `catch where isCorruptTrainingSet(error)` close opened `reader` if open, `try? cache.delete(file)`, and continue loop; exhausted throws `.trainingSet(.fileNotFound)`; `TrainingEngine.make` / non-corrupt errors still close reader and rethrow without deleting training set. (Exact scope per Spec §4.4 #1: `loadAllCandles()` / `loadMeta()` / `maxTick(from:)` inside candidate `do/catch where isCorruptTrainingSet(error)` before `TrainingEngine.make`.)
- `:309-316` (`resumePending`): wrap `loadAllCandles()` + `maxTick(from:)` in a dedicated `do/catch where isCorruptTrainingSet(error)` BEFORE `decodePosition` / `normalizedUniqueIds`: `reader.close()`, `try? cache.delete(file)`, `try pendingRepo.clearPending()`, `return nil`; other errors close reader and rethrow.
- `:497-515` (`buildReviewEngine`): wrap `loadAllCandles()` + `loadMeta()` BEFORE `clearWorking` / `TrainingEngine.make` / `ReviewLedger.state`: on `isCorruptTrainingSet(error)`, `reader.close()`, `try? cache.delete(file)`, throw `AppError.persistence(.dbCorrupted)`.
- `:575-579` (`replay`): wrap `loadAllCandles()` + `loadMeta()` + `maxTick(from:)` BEFORE `TrainingEngine.make`: on `isCorruptTrainingSet(error)`, `reader.close()`, `try? cache.delete(file)`, throw `AppError.persistence(.dbCorrupted)`.
- `:900-906` (`resumePendingReplay`): add `catch where isCorruptTrainingSet(error)` on existing `loadAllCandles()`/`maxTick(from:)` block BEFORE `:928 normalizedUniqueIds`: `reader.close()`, `try? cache.delete(file)`, `try pendingReplayRepo.clearReplay()`, `return nil`.

- [ ] **Step 4: Run all coordinator/persistence tests and commit**

Run: `swift test --package-path ios/Contracts --filter 'TrainingSession|AppRouterTests|Coordinator|ReviewPersistence|HappyPath'`
Expected: PASS.

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator.swift ios/Contracts/Tests/KlineTrainerContractsTests/ ios/Contracts/Tests/KlineTrainerPersistenceTests/
git commit -m "feat(coordinator): evict corrupt v2 cache on loadAllCandles failures across all 5 entry points"
```

---

### Task 5: Render, Partial Synthesis, Marker Resolution & Pixel Draw Regressions

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/PartialAggregateCandle.swift:19-43`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/RenderStateBuilder.swift` (`make`, `visibleCandleRange`, `makeViewport`, `offsetBounds(engine:...)`, `effectiveCurrentCandleIndex`, `currentCandleIndex` — NEVER touch `:80-163`)
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/KLineRenderState.swift:14-60`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/MarkersLayout.swift:19-47`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/KLineView+Markers.swift:13-54`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/KLineView.swift:143-144` (2 lines ONLY)
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingEngine.swift:1016-1025,1110-1113,1731-1745`
- Test: `PartialAggregateCandleTests.swift`, `RenderStateBuilderTests.swift`, `MarkersLayoutTests.swift`, `TrainingEngineCoreTests.swift:182`, `TrainingEngineInteractionTests.swift:198-199`
- Create UIKit Test (for Catalyst `KlineTrainerContractsTests`): `ios/Contracts/Tests/KlineTrainerContractsTests/Render/KLineViewMarkerResolutionPixelTests.swift`

**Interfaces:**
- Consumes: `TrainingSetPeriodSemantics.isCloseLabelled`, `.coverageEnd`, `.candleHasStarted`, `.resolveCandidate`, `.resolveCandidateAndCoverage`
- Produces:
  - `PartialAggregateCandle.synthesize(original: KLineCandle, previousCandle: KLineCandle? = nil, m3: [KLineCandle], tick: Int) -> KLineCandle`
  - `public struct ResolvedMarker: Equatable, Sendable { public let candleIndex: Int; public let direction: TradeDirection }` + `public let resolvedMarkers: [ResolvedMarker]?` on `KLineRenderState` (via defaulted `init` arg `resolvedMarkers: [ResolvedMarker]? = nil`, no inline `= nil` on property)
  - `MarkersLayout.findCandleIndex(for:in:m3:)` & `.markerPlacements(mapper:markers:candles:m3:)` (default `m3: [KLineCandle]? = nil`) + `.resolvedPlacements(mapper:resolvedMarkers:candles:)`
  - `RenderStateBuilder.effectiveCurrentCandleIndex(candles:tick:m3:) -> Int?` + `m3: [KLineCandle]? = nil` on `makeViewport`, `visibleCandleRange`, `currentCandleIndex`
  - `KLineView.drawMarkers(..., resolvedMarkers: [ResolvedMarker]? = nil, candles:)` (guard `!candles.isEmpty` first; when `resolvedMarkers != nil`, render `resolvedPlacements` and return early even if empty; when `nil`, fall back to `markerPlacements`)

- [ ] **Step 1: Migrate render/synthesis/engine fixtures & write failing host + UIKit V8 tests**

1. Update direct fixtures (keeping all existing assertions intact):
   - `PartialAggregateCandleTests.swift`: update `multiM3`, `singleM3`, `datetimeStartImmuneToClampedPredecessor`, `startWithinTick`, `volumeOverflowSaturates` to close-labelled timestamps (`datetime = m3[end].datetime`) & `previousCandle:` where appropriate; keep `malformedAggregateDatetimeClampsNoTrap` untouched asserting `s.datetime == 5 * 180`.
   - `RenderStateBuilderTests.swift` (`:837-870`, `:933`, `:966`, `:1295-1312`), `TrainingEngineCoreTests.swift:182`, `TrainingEngineInteractionTests.swift:198-199`: close-labelled `.m15`/`.m60` datetimes, non-`.m3` `globalIndex = nil`.
2. Add failing host tests (`PartialAggregateCandleTests`, `RenderStateBuilderTests`, `MarkersLayoutTests`):
   - `PartialAggregateCandle`: `15m`/`60m` cross-lunch & cross-day constituents with `previousCandle`, clamped pre-axis predecessor doesn't drop `m3[0]`, in-progress → finished `datetime` continuity, inconsistent close label or `rawStart > tick` fail-closes to `m3[tick].datetime`.
   - `RenderStateBuilder`: `999002.SZ` `monthly [0, 0, 17, 23]` at `tick == 0` renders `2026-03` (index `2`) and `armPanelForDrawing` snapshot equals `0..<3`; deleted weekly-hole keeps `RenderStateBuilder.make` at `w0` without synthesizing future `w1`; unstarted panel returns `effectiveCurrentCandleIndex == nil` / `.empty` / `0..<0` and `applyPinch` is safe no-op without NaN/Inf.
3. Create `ios/Contracts/Tests/KlineTrainerContractsTests/Render/KLineViewMarkerResolutionPixelTests.swift` wrapped in `#if canImport(UIKit)` (note: runs on Catalyst in Task 9) driving `RenderStateBuilder.make` → `KLineView.draw(_:)` pixel assertions:
   - `tick == 0` `monthly [0, 0, 17, 23]` anchors `globalTick == 0` dot on `2026-03` candle center, not `2026-01`;
   - Review mode with `globalTick == 5` trade preloaded: at `tick == 3` (`endGlobalIndex == 7` bar in progress) dot is NOT drawn; at `tick == 5` dot IS drawn;
   - Weekly hole (`w0` + deleted week + visible `w1` in `slice`):
     - **Counter-order test**: `engine.markers` contains `[valid w1 .buy, deleted-week .sell]` (opposite directions, gap marker last): `KLineView.draw(_:)` leaves `w1` dot `.buy` red; counter-check passing `resolvedMarkers: nil` renders `.sell` green over `w1`;
     - **Empty-resolved fallback test (Round 6 Minor #1)**: `engine.markers` contains ONLY `[deleted-week .sell]` (`resolvedMarkers == []`): `KLineView.draw(_:)` draws NO dot on `w1`, while the same slice with `resolvedMarkers: nil` renders green `.sell` dot on `w1`.

- [ ] **Step 2: Run host render/synthesis tests to verify they fail**

Run: `swift test --package-path ios/Contracts --filter 'PartialAggregateCandleTests|RenderStateBuilderTests|MarkersLayoutTests|TrainingEngineCoreTests|TrainingEngineInteractionTests'`
Expected: FAIL (missing `previousCandle:`, `m3:` parameters, `ResolvedMarker`, `effectiveCurrentCandleIndex`).

- [ ] **Step 3: Implement render, partial synthesis, markers, and engine call sites**

- `PartialAggregateCandle.swift:19-43`: implement Spec §4.5.1 branch on `TrainingSetPeriodSemantics.isCloseLabelled(original.period)`, `previousCandle: KLineCandle? = nil`, `isConsistentCloseLabel`, fail-closed `m3[tick...tick]` when violated or `rawStart > tick`.
- `KLineRenderState.swift`: add `ResolvedMarker` struct, `public let resolvedMarkers: [ResolvedMarker]?` (NO `= nil`), and `resolvedMarkers: [ResolvedMarker]? = nil` at end of `init`.
- `MarkersLayout.swift`: add `m3: [KLineCandle]? = nil` to `findCandleIndex` and `markerPlacements`; add `resolvedPlacements(mapper:resolvedMarkers:candles:)`.
- `RenderStateBuilder.swift` (touch ONLY `make`, `visibleCandleRange`, `makeViewport`, `offsetBounds(engine:...)`, `currentCandleIndex` / `effectiveCurrentCandleIndex`; zero edits inside `:80-163`):
  - Implement `effectiveCurrentCandleIndex(candles:tick:m3:) -> Int?` per Spec §4.5.1 (1)–(2); update `currentCandleIndex` compatibility wrapper; handle `nil` safely across `make`, `visibleCandleRange`, `makeViewport`, `offsetBounds`.
  - In `make`: pass `previousCandle: currentIdx > 0 ? candles[currentIdx - 1] : nil` to `PartialAggregateCandle.synthesize`; resolve `resolvedMarkers` by filtering `marker.globalTick <= tick`, resolving `MarkersLayout.findCandleIndex(for: marker, in: candles[...], m3: m3)`, and keeping hits within `slice.indices`.
- `KLineView+Markers.swift:13-54`: add `resolvedMarkers: [ResolvedMarker]? = nil`, `guard !candles.isEmpty else { return }`, compute `resolvedPlacements` when `let resolved = resolvedMarkers` (returning if `resolved.isEmpty`), else guard `!markers.isEmpty` & compute `markerPlacements`.
- `KLineView.swift:143-144`: pass `resolvedMarkers: renderState.resolvedMarkers`.
- `TrainingEngine.swift`: `:1016-1025` (`applyPinch` unstarted-panel & step guard), `:1110-1113` (`armPanelForDrawing` passes `m3: allCandles[.m3]`), `:1731-1745` (`previewCandles()` v2 close-labelled `.m60` & `globalIndex: nil`).

- [ ] **Step 4: Run all host render/engine tests and commit**

Run: `swift test --package-path ios/Contracts --filter 'PartialAggregateCandleTests|RenderStateBuilderTests|MarkersLayoutTests|TrainingEngine'`
Expected: PASS.

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/Render/ ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingEngine.swift ios/Contracts/Tests/KlineTrainerContractsTests/
git commit -m "feat(render): align synthesis, RenderStateBuilder, MarkersLayout, KLineView, and pinch/draw-arm with v2 semantics"
```

---

### Task 6: `PanLinkage` Coverage-End Alignment & Engine Linkage

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/ChartEngine/PanLinkage.swift:1-50`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingEngine.swift:802-814`
- Test: `ios/Contracts/Tests/KlineTrainerContractsTests/PanLinkageTests.swift`
- Modify Test: `ios/Contracts/Tests/KlineTrainerContractsTests/TrainingEnginePanLinkageTests.swift:104-135`, `TrainingEngineDrawingSessionTests.swift:611-618,639-646` (no weakened assertions)

**Interfaces:**
- Consumes: `TrainingSetPeriodSemantics.coverageEnd`, `RenderStateBuilder.effectiveCurrentCandleIndex`
- Produces: `PanLinkage.rightEdgeCoverageEnd(offset:candles:m3:rawVisible:bounds:tick:) -> Int64?`, `PanLinkage.followerOffset(targetCoverageEnd:candles:m3:rawVisible:bounds:tick:) -> CGFloat`, and `propagateLinkage` early-return when leader is unstarted (`nil`).

- [ ] **Step 1: Update linkage test call sites & add failing V9 tests**

- Update `PanLinkageTests.swift` and `TrainingEngineDrawingSessionTests.swift:611-618, 639-646` to `rightEdgeCoverageEnd` / `followerOffset(targetCoverageEnd:...)` keeping every original alignment assertion intact (e.g. `abs(fCov - leaderCov) <= ...` / `upperCov == lowerCov`).
- In `TrainingEnginePanLinkageTests.swift:104-135`: update `makeCrossEngine` `.m15` `datetime = all[.m3]![end].datetime` & `globalIndex = nil`; preserve `#expect(e.lowerPanel.offset > 0)` & `#expect(e.lowerPanel.offset < e.upperPanel.offset)`; verify coverage alignment in `coverageEnd` units (`loCov >= upCov && loCov - upCov <= 5 * 180`).
- Add V9 tests in `PanLinkageTests.swift`: heavy `0`-bucket ties round-trip without collapsing; old-history alignment across periods; non-aligned `15m -> 60m` `>=` boundary; out-of-range clamp first/last; legal pre-axis `0` ties & pre-hole `w0`; unstarted leader returns `rightEdgeCoverageEnd == nil` and `propagateLinkage` leaves follower `offset` unchanged & finite.

- [ ] **Step 2: Run linkage tests to verify fail**

Run: `swift test --package-path ios/Contracts --filter 'PanLinkageTests|TrainingEnginePanLinkageTests|TrainingEngineDrawingSessionTests'`
Expected: FAIL (`rightEdgeCoverageEnd` / `targetCoverageEnd:` missing).

- [ ] **Step 3: Implement `PanLinkage.swift` and `TrainingEngine.propagateLinkage`**

- `PanLinkage.swift`: implement `rightEdgeCoverageEnd` returning `Int64?` (`nil` when `candles` empty or `effectiveCurrentCandleIndex == nil`) and `followerOffset(targetCoverageEnd:...)` using `partitioningIndex { TrainingSetPeriodSemantics.coverageEnd(candle: $0, m3: m3) >= targetCoverageEnd }` + clamping + `offsetBounds`.
- `TrainingEngine.swift:802-814`: call `guard let targetCoverageEnd = PanLinkage.rightEdgeCoverageEnd(..., m3: m3) else { return }`, compute `followerOffset(..., m3: m3)` using `.m3` series, apply delta if changed.

- [ ] **Step 4: Run linkage tests and commit**

Run: `swift test --package-path ios/Contracts --filter 'PanLinkageTests|TrainingEnginePanLinkageTests|TrainingEngineDrawingSessionTests'`
Expected: PASS.

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/ChartEngine/PanLinkage.swift ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingEngine.swift ios/Contracts/Tests/KlineTrainerContractsTests/PanLinkageTests.swift ios/Contracts/Tests/KlineTrainerContractsTests/TrainingEnginePanLinkageTests.swift ios/Contracts/Tests/KlineTrainerContractsTests/TrainingEngineDrawingSessionTests.swift
git commit -m "feat(linkage): align PanLinkage on coverageEnd with nil safety for unstarted panels"
```

---

### Task 7: `DebugFixtureData` Real A-Share Calendar & Full 6-Stage Acceptance Integration

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerPersistence/DebugFixtures/DebugFixtureData.swift:48-192`
- Test: `ios/Contracts/Tests/KlineTrainerPersistenceTests/DebugFixtureDataTests.swift`
- Modify Test: `ios/Contracts/Tests/KlineTrainerPersistenceTests/AppContainerDebugSeedTests.swift`
- Modify Test: `ios/Contracts/Tests/KlineTrainerPersistenceTests/DownloadAcceptanceRunnerIntegrationTests.swift`

**Interfaces:**
- Consumes: `TrainingSetPeriodSemantics`, `DownloadAcceptanceRunner` (`TRAINING_SET_SCHEMA_VERSION = 2`), `DefaultTrainingSetDBFactory`, `DefaultTrainingSetReader`, `TrainingSessionCoordinator`
- Produces: Real `Asia/Shanghai` A-share calendar `DebugFixtureData.make(m3Count:beforeM3Count:)` (80 `m3`/day, weekend skip, close-labelled `m15`/`m60`, real calendar `daily`/`weekly`/`monthly`, pre-axis `0`-bucket history on `weekly`/`monthly` guaranteeing `>= 80` rows at full load `19,200`, `startYearMonth` derived `records`); V6 & V10 `DebugFixtureData` smoke tests.

- [ ] **Step 1: Add failing `DebugFixtureData` calendar & full-load smoke tests + V6 Reject A/B & 6-stage v2 integration tests**

- In `DebugFixtureDataTests.swift`: assert weekday-only 80 `m3`/day schedule (`09:33..11:30`, `13:03..15:00` Shanghai), close-labelled `.m15`/`.m60`, derived `endGlobalIndex`, `records` `startYear`/`startMonth` matching `TrainingSetPeriodSemantics.startYearMonth(from: seed.meta.startDatetime)`, and a full-load `DebugTrainingSetWriter.write` → `DefaultTrainingSetDBFactory.openAndVerify(expectedSchemaVersion: 2)` → `DefaultTrainingSetReader.loadAllCandles()` → `TrainingSessionCoordinator.startNewNormalSession()` smoke test.
- In `DownloadAcceptanceRunnerIntegrationTests.swift`:
  - Update existing integration tests (`meta.schemaVersion = 2`, valid v2 candles);
  - Add **Reject Set A**: v1 zip rejected as `.rejected(.trainingSet(.versionMismatch(expected: 2, got: 1)))`;
  - Add **Reject Set B**: v2 zip with stale-formula candle index rejected during `startNewNormalSession` as `.dbCorrupted` after passing `openAndVerify`;
  - Add **Full 6-stage pipeline** with real `DefaultTrainingSetDataVerifier` (`before >= 30`, `monthly after >= 8`) using a calendar-valid v2 zip → `DownloadAcceptanceRunner.run` `.confirmed` → `TrainingSessionCoordinator.startNewNormalSession` succeeds.

- [ ] **Step 2: Run targeted tests to verify they fail**

Run: `swift test --package-path ios/Contracts --filter 'DebugFixtureDataTests|AppContainerDebugSeedTests|DownloadAcceptanceRunnerIntegrationTests'`
Expected: FAIL (legacy fixed-180s `DebugFixtureData` violates v2 reader rules & calendar assertions).

- [ ] **Step 3: Implement calendar-aligned `DebugFixtureData` & update `AppContainerDebugSeedTests`**

- In `DebugFixtureData.swift`: generate real trading-day `m3` sequence in `Asia/Shanghai` (80/day skipping Sat/Sun); compute `m15`/`m60` close-labelled groups and `daily`/`weekly`/`monthly` `00:00` calendar groups using `TrainingSetPeriodSemantics.derivedEndGlobalIndex`; extend `weekly` and `monthly` backwards with pre-axis calendar history (`endGlobalIndex == 0`, same weekday/day price walk + `FixtureIndicatorMath`) so full-load `19,200` maintains `>= 80` `weekly`/`monthly` and `>= 240` `daily`/`m60`; derive `records` `startYear`/`startMonth` via `TrainingSetPeriodSemantics.startYearMonth(from: meta.startDatetime)`.
- Update any stale fixed-epoch assumptions in `AppContainerDebugSeedTests.swift`.

- [ ] **Step 4: Run tests and commit**

Run: `swift test --package-path ios/Contracts --filter 'DebugFixtureDataTests|AppContainerDebugSeedTests|DownloadAcceptanceRunnerIntegrationTests'`
Expected: PASS.

```bash
git add ios/Contracts/Sources/KlineTrainerPersistence/DebugFixtures/DebugFixtureData.swift ios/Contracts/Tests/KlineTrainerPersistenceTests/DebugFixtureDataTests.swift ios/Contracts/Tests/KlineTrainerPersistenceTests/AppContainerDebugSeedTests.swift ios/Contracts/Tests/KlineTrainerPersistenceTests/DownloadAcceptanceRunnerIntegrationTests.swift
git commit -m "feat(fixtures): align DebugFixtureData with A-share calendar v2 schema and verify 6-stage acceptance"
```

---

### Task 8: Cross-End Shared Fixture Integration (`999002.SZ_1774972800.zip`)

**Files:**
- Create: `ios/Contracts/Tests/KlineTrainerPersistenceTests/CrossEndContractFixtureIntegrationTests.swift`
- Read-only Fixture (DO NOT MODIFY): `tests/contract-fixtures/training-set/999002.SZ_1774972800.zip`

**Interfaces:**
- Consumes: `DefaultZipIntegrityVerifier`, `DefaultZipExtractor`, `DefaultTrainingSetDBFactory`, `DefaultTrainingSetReader`, `DefaultFileSystemCacheManager`, `TrainingSessionCoordinator`, `PreviewTrainingSetReader`
- Produces: End-to-end verification closing the backend artifact ↔ App reader seam on the real `.db`-member v2 zip.

- [ ] **Step 1: Write `CrossEndContractFixtureIntegrationTests.swift`**

- Resolve repo root from `#filePath`, read `tests/contract-fixtures/training-set/999002.SZ_1774972800.zip` bytes, compute IEEE CRC32 dynamically (`crcHex`, never hardcoded).
- Run `DefaultZipIntegrityVerifier.verify` → `DefaultZipExtractor.extract` (assert extracted file ends in `999002.SZ_1774972800.db`) → `DefaultTrainingSetDBFactory.openAndVerify(expectedSchemaVersion: TRAINING_SET_SCHEMA_VERSION)` → `loadMeta()` & `loadAllCandles()` → `DefaultFileSystemCacheManager.store` → `TrainingSessionCoordinator.startNewNormalSession()`.
- Assert `monthly` count with `endGlobalIndex == 0` is `>= 2`; assert exact `endGlobalIndex` vectors matching `tests/contract-fixtures/training-set/README.md`:
  - `.m3`: `Array(0...23)`, `.m15`: `[3, 5, 9, 11, 15, 17, 21, 23]`, `.m60`: `[5, 11, 17, 23]`, `.daily`: `[0, 5, 11, 17, 23]`, `.weekly`: `[0, 5]`, `.monthly`: `[0, 0, 17, 23]`;
  - Assert `meta == ("999002.SZ", "跨端契约样例", 1774972800, 1775059199)`;
  - Also load those candles into `PreviewTrainingSetReader` and verify `.loadAllCandles()` succeeds identically.

- [ ] **Step 2: Run the cross-end fixture test to confirm Green on Task 1–4 code (and verify Red if zip extractor or reader rejected `.db`/v2)**

Run: `swift test --package-path ios/Contracts --filter CrossEndContractFixtureIntegrationTests`
Expected: PASS.

- [ ] **Step 3: Commit**

```bash
git add ios/Contracts/Tests/KlineTrainerPersistenceTests/CrossEndContractFixtureIntegrationTests.swift
git commit -m "test(persistence): add end-to-end integration test against Slice 1 shared fixture 999002.SZ"
```

---

### Task 9: Top-Level `CONTRACT_VERSION` Bump, Tri-Party Guards & Full Verification Gates

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Models/Models.swift:7` (`"1.15"` → `"1.16"`)
- Modify: `backend/qmt_pilot_db.py:827` (`"1.15"` → `"1.16"`)
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/ModelsTests.swift:7-8` & `RenderStateBuilderTests.swift:1238,1260`
- Modify: `ios/Contracts/Tests/KlineTrainerPersistenceTests/M01MatrixSyncGuardTests.swift:52,64-82`
- Modify: `docs/governance/m01-schema-versioning-contract.md:29,31` (+ `"1.15" -> "1.16"` Category A bump entry)
- Modify: `kline_trainer_modules_v1.4.md:146,1882,2239` (remove `_TRANSITION_NOTE`, keep value `2` & `:2302` R03)
- Modify: `backend/tests/test_frozen_contract_texts.py` (Guard ① bilingual `ios/` scan + Guard ② tri-party convergence + self-tests)
- Sync Catalyst Baselines (per Step 5 real Catalyst run): `.github/scripts/catalyst-uikit-baseline.txt`, `.github/scripts/fixtures/pass-main-current.log`, `.github/scripts/fixtures/all-passed.tests.json`, `.github/scripts/catalyst-total-baseline.txt` (if total > ±30 delta), `.github/scripts/catalyst-gate.test.sh:620-628`

**Interfaces:**
- Produces: `"1.16"` alignment across Swift, Python, `m01`, and tests; converged tri-party schema guard; synchronized Catalyst & iOS App build gates.

- [ ] **Step 1: Upgrade `backend/tests/test_frozen_contract_texts.py` (Write failing converged guards + self-tests first)**

- Expand Guard ① `_SCOPE_DIRS` to include `REPO_ROOT / "ios"` scanning `.swift` files (skipping `.build/`) + case-insensitive bilingual matching (`严格递增` OR `strictly increasing`) paired with any of `global_index`, `end_global_index`, `globalIndex`, `endGlobalIndex` on the same line or adjacent comment lines (unless explicitly exempted as rewritten dual-clause OR explicitly `.m3`-scoped). Include self-tests verifying Chinese old wording, English `per-period strictly increasing endGlobalIndex`, and Swift `globalIndex` old wording fail, while `.m3`/`datetime`/`ticket_index`/lineWidth pass.
- Upgrade Guard ② to tri-party convergence (`assert` `modules` 3 refs & `m01` `:31` == DDL version `2` with **0** `_TRANSITION_NOTE` hits; DDL + `generate_training_sets.py` `^SCHEMA_VERSION = 2\b` + executable `^PRAGMA user_version = 2;` with `re.M` anchoring `:370`; `DownloadAcceptanceRunner.swift` `^public let TRAINING_SET_SCHEMA_VERSION = 2\b`; `TrainingSessionCoordinator.swift` `expectedSchemaVersion: TRAINING_SET_SCHEMA_VERSION` and zero `expectedSchemaVersion: 1`). Include self-tests proving executable-only `PRAGMA` rollback or remaining `_TRANSITION_NOTE` fails.

- [ ] **Step 2: Run `pytest backend/tests/test_frozen_contract_texts.py` to confirm Red before doc/constant bump**

Run: `pytest backend/tests/test_frozen_contract_texts.py -v`
Expected: FAIL (`_TRANSITION_NOTE` still present, `TRAINING_SET_SCHEMA_VERSION` guard mismatch, or doc notes pending removal).

- [ ] **Step 3: Apply `"1.16"` bump, doc transition-note removal, and updated guard assertions**

- Set `CONTRACT_VERSION = "1.16"` in `Models.swift:7` and `backend/qmt_pilot_db.py:827`.
- Update `ModelsTests.swift:7-8`, `RenderStateBuilderTests.swift:1238,1260`, and `M01MatrixSyncGuardTests.swift:52,64-82`.
- Update `docs/governance/m01-schema-versioning-contract.md` (`:29` `"1.16"`, `:31` remove `_TRANSITION_NOTE`, append Category A `"1.15"` → `"1.16"` bump entry) and remove `:146`, `:1882`, `:2239` `_TRANSITION_NOTE` from `kline_trainer_modules_v1.4.md`.

- [ ] **Step 4: Run Host Swift tests & Backend pytest**

Run:
- `swift test --package-path ios/Contracts`
- `pytest backend/tests/test_frozen_contract_texts.py backend/tests/test_trainingset_contract_fixture.py backend/tests/test_qmt_pilot_db.py backend/tests/test_training_set_ddl_no_drift.py backend/tests/test_insert_schema_version_guard.py -v`
Expected: 100% PASS (all Swift targets + all backend contract/pilot/DDL/fixture pytest suites).

- [ ] **Step 5: Run Mac Catalyst test build (`set -o pipefail`), sync baseline artifacts, and verify both Catalyst gates**

1. Regenerate expected UIKit baseline list:
   `python3 .github/scripts/uikit-expected-tests.py > .github/scripts/catalyst-uikit-baseline.txt`
2. Run real Catalyst test build inside `ios/Contracts` with `set -o pipefail` (exit `0` required before proceeding):
   ```bash
   (cd ios/Contracts && set -o pipefail && xcodebuild test \
     -scheme KlineTrainerContracts-Package \
     -destination 'platform=macOS,variant=Mac Catalyst' \
     -only-testing:KlineTrainerContractsTests \
     -derivedDataPath /tmp/derived \
     -resultBundlePath /tmp/catalyst.xcresult 2>&1 | tee /tmp/catalyst-build.log)
   ```
3. Sync `.github/scripts/fixtures/pass-main-current.log` (trimmed verbatim from `/tmp/catalyst-build.log`, no hand-written lines) and `.github/scripts/fixtures/all-passed.tests.json` (exported via `bash .github/scripts/catalyst-result-tests.sh /tmp/catalyst.xcresult` or xcresulttool helper per `.github/scripts/catalyst-gate.test.sh:614-628`); update `.github/scripts/catalyst-total-baseline.txt` if needed per G7 `±30` delta and `.github/scripts/catalyst-gate.test.sh:620-628` echoed total assertion.
4. Run both Catalyst gates:
   - `bash .github/scripts/catalyst-gate.test.sh` (Expected: PASS, exit 0)
   - `bash .github/scripts/catalyst-gate.sh /tmp/catalyst-build.log` (Expected: `GATE PASS`, exit 0)

- [ ] **Step 6: Run iOS App build gate (`set -o pipefail`)**

```bash
set -o pipefail && xcodebuild build \
  -project ios/KlineTrainer/KlineTrainer.xcodeproj \
  -scheme KlineTrainer \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath /tmp/app-derived \
  CODE_SIGNING_ALLOWED=NO 2>&1 | tee /tmp/app-build.log
```
Verify exit code `0`, `grep -F "** BUILD SUCCEEDED **" /tmp/app-build.log`, no `** BUILD FAILED **`, and no `(^|[[:space:]])error:`.

- [ ] **Step 7: Parallel Isolation Diff Audit & Final Commit**

Run `git diff --name-only origin/main..HEAD` and verify ZERO touches to Track A/B/C forbidden paths and `RenderStateBuilder.swift:80-163` / `KLineView.swift:138-142,149-159`. Commit all Task 9 changes:

```bash
git add ios/Contracts/ backend/ docs/governance/m01-schema-versioning-contract.md kline_trainer_modules_v1.4.md .github/scripts/
git commit -m "chore(contracts): bump CONTRACT_VERSION to 1.16, upgrade tri-party guards, and sync Catalyst baselines"
```
