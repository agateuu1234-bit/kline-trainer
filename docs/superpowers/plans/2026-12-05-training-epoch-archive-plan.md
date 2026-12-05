# 资金轮次与战绩存档（Training Epoch / Capital Ledger Archive）Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Implement isolated training epochs (`TrainingEpoch`), atomic capital rollover/archiving (`0011_v1.18_training_epochs`, `CONTRACT_VERSION = "1.18"`), whole-archive deletion, active-epoch Home/Analytics parity, normalized `1.00` Career analytics, and deterministic concurrency/M0.4 gates on branch `feat/training-epoch-archive`.

**Architecture:** Add `training_epochs` (with single-active partial unique index) + `training_epoch_sequence` (monotonic non-reusable numbering and `allows_missing_total_capital`) and bind `training_records` / `pending_training` via `epoch_id` foreign keys and triggers without modifying frozen v1.4 `ios/sql/app_schema_v1.sql`. Introduce a cohesive `EpochRepository` protocol + Foundation-only career/archive engines + `@MainActor` 5-state `OperationPhase` & tokenized teardown (`TrainingTeardownHooks` in `TrainingView+Teardown.swift`), keeping `RecordRepository`, `AppRouter.init`, and `HomeView.init` source-compatible.

**Tech Stack:** Swift 6.0 (strict concurrency), Foundation, GRDB 6.29+, SwiftUI (iOS 17+ / macOS 14+ / Mac Catalyst), Python 3 / pytest, Swift Testing, XCTest.

**Spec:** [docs/superpowers/specs/2026-12-05-training-epoch-archive-design.md](../specs/2026-12-05-training-epoch-archive-design.md)

> **Governance Carry-Forward Note (Option A Approved):** The L3 Spec Review reached its `8 / 8 / 8` round cap with status **`BLOCKED`** (`0 Critical`, `3 localized Majors` remaining in Spec §3.2.3/§3.3/§5.1/§6; never treated as `PASS`). Per user approval of **Option A**, Spec retains its truthful `BLOCKED` record and all 3 deterministic fixes (`R8 #3`, `R8 #4`, `R8 #5`) are incorporated directly into Tasks 3 & 5 below for independent verification by **L3 Plan Review** and **L3 Pre-PR Review**.

---

## Global Constraints

- `CONTRACT_VERSION` = `"1.18"` (`Models.swift`, `backend/qmt_pilot_db.py`, `docs/governance/m01-schema-versioning-contract.md`); `app.sqlite GRDB migration` = `0011_v1.18_training_epochs` (`PRAGMA user_version = 9`); Swift model version = `1.5`.
- `ios/sql/app_schema_v1.sql` remains untouched (v1.4 frozen baseline verified by `scripts/check_app_schema_drift.sh`); PostgreSQL schema & training-set SQLite (`user_version = 2`) remain untouched.
- Backend cutover is explicit fail-closed: `backend/qmt_pilot_db.py:25-34,290-296` defines `CONTRACT_VERSION = "1.18"` and enforces the pilot DB sentinel (no pilot DB schema migration implied), while `backend/publish_export.py:151-154` and `backend/publish_manifest.py:194-197` reject `"1.17"` pilot reports and publish bundles.
- **Unsigned formatting:** Zero `+` or `-` characters in any formatted PnL, return rate, or drawdown string; represent direction purely via `HomeSurfaceTheme` / `ProfitSign` colors and `↗` / `↘` arrows.
- **Intentional Plan override of Spec §3.3 (`L383`) for `pending_training`:** `loadLedgerSnapshot()` validates the single `id = 1` `pending_training` row via `PendingTrainingRepositoryImpl.loadPending(db)` (keeping `pending_replay` lightweight via `PendingReplayRepositoryImpl.loadReplaySlotInfo(db)?.recordId` and `reviewMarkers` via SQL `(saved_drawings IS NOT NULL) AS has_saved` with zero full-table JSON decoding) so a present-but-unreadable `pending_training` row throws `.dbCorrupted` cleanly while `probeActiveEpoch()` returns `.valid`.
- **Blind-test anti-spoiler:** Analytics and archive summaries must never read or surface `pending_training` or `pending_replay`.
- **Archive deletion rule:** Only `archived` epochs may be deleted (single-transaction whole-epoch cascade); never delete active epoch or single records; 0-record active epoch resets update in-place (`revision += 1`) producing zero 0-record archives.
- **M0.4 Error Gate:** Satisfy Gate 1 (runtime failure injection + `docs/acceptance/feat-training-epoch-archive-m04.md`) and Gate 2 (`scripts/check_p4_apperror_gate.sh` + `tests/scripts/test-check-p4-apperror-gate.sh`) across all 7 persistence files (`DefaultAppDB.swift`, `DefaultAppDB+EpochRepository.swift`, `EpochRepositoryImpl.swift`, `SettingsDAOImpl.swift`, `PendingReplayRepositoryImpl.swift`, `PendingTrainingRepositoryImpl.swift`, `RecordRepositoryImpl.swift`) with zero exemptions or gate weakening.
- **M0.5 Concurrency & SwiftLint:** Single writer `DatabaseQueue`, `@MainActor` UI/router, `Sendable` models, no `@MainActor` access inside `Task.detached`; `< 500` LOC/file, `< 350` LOC/type, `< 60` LOC/func, `<= 6` params, zero `!` force unwraps (pre-existing `TrainingView.swift` 1,115 LOC and `InMemoryFakes.swift` 826 LOC exempted; use `TrainingView+Teardown.swift` & `TrainingSessionCoordinator+Epochs.swift` to keep modified files/types bounded).
- Never modify `Package.resolved`, introduce third-party chart libraries, alter `TrainingEngine`/`Drawing`/`Render` cores, or alter `docs/superpowers/acceptance/2026-09-01-finalize-alert-truthful-exit.md`.

## Review Focus

1. **Untouched v8 empty upgrade vs pristine fresh install (`allows_missing_total_capital`)** → fresh install preserves empty `settings` (`allows_missing_total_capital = 1`), whereas an untouched v8 empty upgrade sets `allows_missing_total_capital = 0` and persists `total_capital = 1_000_000` (pinned in Task 2 `AppDB0011EpochMigrationTests`).
2. **`[R8 #3]` M0.4 Gate 2 ±10-line translation window, `DefaultAppDB` bare rethrows & Gate 1 full public API map** → `RecordRepositoryImpl.swift:295-317` `DrawingStyle.init(from:)` translates `try decoder.container(...)` inside a short helper within ±10 lines, `DefaultAppDB.swift` moves `FileManager.default.createDirectory` into a `<= 8`-line `ensureParentDirectory(at:)` helper and routes `L256-317` `ReviewArchiveRepository` bare `throw e` sites through `internal func performRead`/`performWrite`, and `docs/acceptance/feat-training-epoch-archive-m04.md` covers all 7 persistence files + all new/modified public throwing APIs (pinned in Task 3).
3. **Superseded reload vs epoch corruption & 0-balance bankrupt epoch** → `.superseded` reload outside repair `catch` never triggers `repairActiveEpochPreservingSettings()`, bankrupt `0` balance fails closed with `.trade(.insufficientCash)` on start/resume/finalize, and 0-record bankrupt Home/Analytics display neutral `¥ 0.00` / `0.00%` (pinned in Tasks 3, 4, 5).
4. **`[R8 #4]` Stranded analytics `trade_operations` on teardown/launch abort or range-only switch** → `cancelSessionTeardown` and `continueTraining()` nil-resume exit invoke `transitionToIdleAndRefreshAnalyticsIfNeeded()`, and `selectAnalyticsRange` preserves same-scope in-flight fetch without cancelling it (pinned in Task 5 `AppRouterEpochsTests`).
5. **`[R8 #5]` Finalize-alert source guard sync (`Render/FinalizeFailureAlertSourceGuardTests.swift:450-505`)** → `destructiveButtonIsMarked` and the other 4 affected guards verify `.destructive` role & button wiring inside `TrainingView.swift` alert slice while following real `lifecycle.discard()`, zero `try?`, and tokenized `completeExit`/`cancelTeardown` into `TrainingView+Teardown.swift` (pinned in Task 5).

---

## File Structure Map

| Action | File | Responsibility & LOC Cap |
|---|---|---|
| Create | `ios/Contracts/Sources/KlineTrainerContracts/Models/TrainingEpoch.swift` | `TrainingEpoch*`, `LedgerNumericBounds` (Foundation-only, `< 120` LOC) |
| Create | `ios/Contracts/Sources/KlineTrainerContracts/Persistence/EpochRepository.swift` | `EpochStatistics`, `EpochAuxiliaryContext`, `EpochLedgerSnapshot`, `EpochRepository` (`< 100` LOC) |
| Create | `ios/Contracts/Sources/KlineTrainerPersistence/Internal/EpochRepositoryImpl.swift` | Initial `activeEpoch`/`assertActiveEpoch` slice in Task 2; T1–T4 ledger mutations & monotonic sequence in Task 3 (`< 350` LOC) |
| Create | `ios/Contracts/Sources/KlineTrainerPersistence/DefaultAppDB+EpochRepository.swift` | `EpochRepository` conformance on `DefaultAppDB` via `internal func performRead`/`performWrite` (`< 120` LOC) |
| Create | `ios/Contracts/Sources/KlineTrainerContracts/PreviewFakes/InMemoryAppLedger.swift` | Thread-safe shared ledger fake backing `AppRouterTests` & `AppRouterEpochsTests` (`< 350` LOC) |
| Create | `ios/Contracts/Sources/KlineTrainerContracts/UI/AnalyticsEpochModels.swift` | `AnalyticsScope`, `AnalyticsEquityMode`, `AnalyticsBuildOptions` (`Foundation` only, `< 80` LOC) |
| Create | `ios/Contracts/Sources/KlineTrainerContracts/UI/AnalyticsCareerEngine.swift` | Normalized `1.00` NAV compounding, return payoff ratio, Card 4 career FIFO (`Foundation` only, `< 220` LOC) |
| Create | `ios/Contracts/Sources/KlineTrainerContracts/UI/EpochArchiveContent.swift` | `EpochSummaryRow`, `EpochSessionRow` pure builders (`Foundation` only, `< 180` LOC) |
| Create | `ios/Contracts/Sources/KlineTrainerContracts/App/AppRouter+Epochs.swift` | Epoch CRUD/resets/repair, `performLoadHome`, `transitionToIdleAndRefreshAnalyticsIfNeeded` (`< 300` LOC) |
| Create | `ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingView+Teardown.swift` | `TrainingTeardownHooks` & tokenized exit/discard/settlement helpers (`< 150` LOC) |
| Create | `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator+Epochs.swift` | Extracted epoch/balance start & finalize helpers keeping `TrainingSessionCoordinator` `< 500` LOC (`< 100` LOC) |
| Create | `ios/Contracts/Sources/KlineTrainerContracts/UI/AnalyticsEpochBarView.swift` | Compact analytics epoch bar (`< 120` LOC) |
| Create | `ios/Contracts/Sources/KlineTrainerContracts/UI/EpochArchiveSheetView.swift` | Career + active + archived epoch manager sheet + metadata editor (`< 350` LOC) |
| Create | `ios/Contracts/Sources/KlineTrainerContracts/UI/AnalyticsEpochRecordsCardView.swift` | Full session list for archived epochs (`< 140` LOC) |
| Create | `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsPanel+Recovery.swift` | Extracted recovery section keeping `SettingsPanel.swift` `< 500` LOC (`< 140` LOC) |
| Create | `scripts/check_p4_apperror_gate.sh` & `tests/scripts/test-check-p4-apperror-gate.sh` | M0.4 Gate 2 static checker across all 7 persistence files + self-tests |
| Create | `docs/acceptance/feat-training-epoch-archive-m04.md` | M0.4 Gate 1 complete public API -> failure-injection evidence table |
| Create | `ios/Contracts/Tests/KlineTrainerPersistenceTests/AppRouterSQLiteIntegrationTests.swift` | Task 5 real-SQLite `AppRouter` end-to-end loop (`Spec:714`) & corrupt-pending recovery |
| Modify | `ios/Contracts/Sources/KlineTrainerContracts/Models/Models.swift` | `CONTRACT_VERSION = "1.18"` (cut over atomically in Task 2) |
| Modify | `backend/qmt_pilot_db.py`, `docs/governance/m01-schema-versioning-contract.md` | Bump to `"1.18"`, `0011_v1.18_training_epochs`, Swift `1.5` (Task 2) |
| Modify | `ios/Contracts/Sources/KlineTrainerContracts/AppState.swift` | `epochId`/`epochRevision` + `withEpoch(id:revision:)` on `TrainingRecord` & `PendingTraining` (`< 485` LOC, landed in Task 2 with `"1.18"` Codable cutover) |
| Modify | `ios/Contracts/Sources/KlineTrainerContracts/Persistence/TrainingResetPort.swift` | Required `updateInitialCapitalAndResetTrainingProgress(toCapital:)` |
| Modify | `ios/Contracts/Sources/KlineTrainerContracts/Settings/SettingsStore.swift` | Atomic `updateInitialCapitalAndReset` & `serializeLedgerMutation` |
| Modify | `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator.swift` | Authoritative balance via `activeBalance()`, epoch binding, zero-balance `.insufficientCash` (`< 500` LOC via `+Epochs.swift`) |
| Modify | `ios/Contracts/Sources/KlineTrainerContracts/PreviewFakes/InMemoryFakes.swift` | Shared `InMemoryAppLedger` hooks + `EpochRepository` conformance (pre-existing 826 LOC exempted) |
| Modify | `ios/Contracts/Sources/KlineTrainerPersistence/Internal/AppDBMigrations.swift` | `migrate(_:upTo:)`, `makeMigrator(isFreshDatabase:)`, `0011_v1.18_training_epochs` |
| Modify | `ios/Contracts/Sources/KlineTrainerPersistence/DefaultAppDB.swift` | `ensureParentDirectory` (`<= 8` LOC), `openDatabase(path:prepareDatabaseHook:busyCallback:)` + `onLedgerSnapshotAfterFirstQuery` immutable hooks (Swift 6 checked `Sendable`), `internal func performRead`/`performWrite` (zero bare `throw` incl. `L256-317`), T1–T2 (`< 460` LOC) |
| Modify | `ios/Contracts/Sources/KlineTrainerPersistence/Internal/{Record,PendingTraining,PendingReplay,ReviewArchive}RepositoryImpl.swift` | `epoch_id` binding, `DrawingStyle` decoder helper (R8 #3), replay orphan guard, `IS NOT NULL` marker projection |
| Modify | `ios/Contracts/Sources/KlineTrainerPersistence/AppContainer.swift` | Widen `public let db` (`L9`) to `any AppDB & EpochRepository & TrainingResetPort` |
| Modify | `ios/Contracts/Sources/KlineTrainerPersistence/DebugFixtures/AppContainer+DebugSeed.swift` | Narrow capability parameter `db: any AppDB & EpochRepository & TrainingResetPort` + real `reset` → `finalizeSession` → matching `pending` |
| Modify | `ios/Contracts/Sources/KlineTrainerContracts/UI/{AnalyticsContent,HomeContent}.swift` | `id ASC` order, `.capital` overflow + `hasAuthoritativeHero`, career delegation, `configuredCapital` (`< 495` LOC) |
| Modify | `ios/Contracts/Sources/KlineTrainerContracts/App/{AppRouter,AppRouter+Analytics,AppRootView}.swift` & `UI/HistoryDialogPresentation.swift` | 5-state `OperationPhase`, `HomeLoadOutcome`, `ActiveEpochProbeResult`, R8 #4 idle/range fixes, `AppNavigationPathReducer.handlePathChange` rejected-pop restoration; Task 5 wires `.training` teardown, `handleNavPathChange`, & `.settlement` dismiss only, Task 6 wires analytics/archive/recovery UI |
| Modify | `ios/Contracts/Sources/KlineTrainerContracts/UI/{HomeAssetCardView,HomeView,AnalyticsView,AnalyticsEquityCardView,SettingsPanelContent,SettingsPanel,SettingsInitialCapitalView,TrainingView}.swift` | Modular UI wiring + minimal `TrainingView.swift` hook wiring (`< 500` LOC on all except exempted `TrainingView.swift`) |

---

### Task 1: Epoch Core Models & `EpochRepository` Protocol (Non-`Codable`, `"1.17"` Intact)

**Files:**
- Create: `ios/Contracts/Sources/KlineTrainerContracts/Models/TrainingEpoch.swift`
- Create: `ios/Contracts/Sources/KlineTrainerContracts/Persistence/EpochRepository.swift`
- Create: `ios/Contracts/Tests/KlineTrainerContractsTests/TrainingEpochModelsTests.swift`

**Interfaces:**
- Produces:
  - `TrainingEpochStatus` (`.active`, `.archived`), `TrainingEpochMetadataLimits` (`maxCustomNameLength = 30`, `maxNoteLength = 120`, `normalizeName(_:) throws -> String?`, `normalizeNote(_:) throws -> String?`), `TrainingEpochDetails`, `TrainingEpoch` (6-param `init(id:epochNumber:initialCapital:startedAt:status:details:)`)
  - `LedgerNumericBounds` (`openingCapitalTolerance = 1e-6`, `openingCapitalMatches(_ candidate: Double, expected: Double) -> Bool`)
  - `EpochStatistics`, `EpochAuxiliaryContext`, `EpochLedgerSnapshot`, `EpochRepository` (10 sync throwing requirements: `listEpochs`, `activeEpoch`, `activeBalance`, `listRecords(epochId:limit:)`, `statistics(epochId:)`, `loadLedgerSnapshot`, `loadLedgerSnapshotIgnoringPending`, `updateEpochMetadata(id:customName:note:)`, `deleteArchivedEpoch(id:)`, `repairActiveEpochPreservingSettings`)

- [ ] **Step 1: Write failing unit tests for epoch models, metadata limits, and `openingCapitalMatches`**

Create `ios/Contracts/Tests/KlineTrainerContractsTests/TrainingEpochModelsTests.swift` asserting:
- `TrainingEpochMetadataLimits.normalizeName("  第1阶段  ") == "第1阶段"`, whitespace-only returns `nil`, 31-character input throws `AppError.internalError`; same for `normalizeNote` at 120 / 121 chars.
- `TrainingEpoch.displayName` falls back to `"第 \(epochNumber) 期"` when `customName == nil`.
- `LedgerNumericBounds.openingCapitalMatches`: `(100_000.0 + 5e-7, 100_000.0) == true`, `(100_000.009, 100_000.0) == false`, `(0, 0) == false`, `(.nan, 100_000) == false`.

- [ ] **Step 2: Run tests to verify failure**

Run: `swift test --package-path ios/Contracts --filter "TrainingEpochModelsTests"`
Expected: FAIL compilation — missing `TrainingEpoch`, `EpochRepository`, `LedgerNumericBounds`.

- [ ] **Step 3: Implement models & `EpochRepository` protocol**

- Implement `TrainingEpoch.swift` and `EpochRepository.swift` strictly importing `Foundation` only, keeping every initializer `<= 6` parameters.
- Leave `AppState.swift` (`Codable` wire types), `CONTRACT_VERSION = "1.17"`, Python, and M0.1 untouched in Task 1 so both `M0.1` (`m01-schema-versioning-contract.md:29-33`) and `test_frozen_contract_texts.py` remain 100% consistent commit-by-commit until Task 2 atomically adds `AppState` `Codable` epoch fields alongside `"1.18"`, `0011_v1.18_training_epochs`, and Swift model `1.5`.

- [ ] **Step 4: Run model tests to verify pass**

Run: `swift test --package-path ios/Contracts --filter "TrainingEpochModelsTests"`
Expected: PASS (0 failures).

- [ ] **Step 5: Commit Task 1**

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/Models/TrainingEpoch.swift \
  ios/Contracts/Sources/KlineTrainerContracts/Persistence/EpochRepository.swift \
  ios/Contracts/Tests/KlineTrainerContractsTests/TrainingEpochModelsTests.swift
git commit -m "feat(contracts): add non-Codable TrainingEpoch models and EpochRepository protocol"
```

---

### Task 2: SQLite Migration `0011_v1.18_training_epochs` (`user_version = 9`), Atomic `"1.18"` & `AppState` `Codable` Cutover, Schema Column Wiring & Migration Tests

**Files:**
- Create: `ios/Contracts/Sources/KlineTrainerPersistence/Internal/EpochRepositoryImpl.swift` (initial `activeEpoch(_ db:)` & `assertActiveEpoch(_ db:, id:)` slice for green unstamped legacy `insertRecord` cutover)
- Create: `ios/Contracts/Tests/KlineTrainerPersistenceTests/AppDB0011EpochMigrationTests.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Models/TrainingEpoch.swift` (add `Codable` conformance to `TrainingEpochStatus`, `TrainingEpochDetails`, and `TrainingEpoch` per Spec `§3.1.1` atomically with `"1.18"` & Swift model `1.5`)
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/AppState.swift` (`epochId`/`epochRevision`/`withEpoch(id:revision:)` + `PendingTraining.CodingKeys`/explicit `encode(to:)` & `decodeIfPresent` on `TrainingRecord` & `PendingTraining`, existing `init` signatures unchanged)
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/TrainingEpochModelsTests.swift` (append `TrainingEpoch*` `Codable` round trips AND `TrainingRecord`/`PendingTraining` backward-compat + stamped encode/decode round-trip + `.withEpoch` tests alongside `"1.18"` Swift model `1.5` cutover)
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Models/Models.swift:7`
- Modify: `backend/qmt_pilot_db.py:25`
- Modify: `docs/governance/m01-schema-versioning-contract.md:29-33` (+ bump note after L74 for `"1.18"`, `0011_v1.18_training_epochs`, Swift `1.5`)
- Modify: `backend/tests/{test_frozen_contract_texts.py,test_qmt_pilot_db.py,test_publish_bundle.py}`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/{ModelsTests.swift,Render/RenderStateBuilderTests.swift,Drawing/CycleFibTimeRulerIntegrationTests.swift}`
- Modify: `ios/Contracts/Sources/KlineTrainerPersistence/Internal/AppDBMigrations.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerPersistence/DefaultAppDB.swift:34` (`AppDBMigrations.migrate(dbQueue)`)
- Modify: `ios/Contracts/Sources/KlineTrainerPersistence/Internal/RecordRepositoryImpl.swift` (select/insert `epoch_id` binding `rec.epochId ?? EpochRepositoryImpl.activeEpoch(db).id` and validating `status == 'active'`)
- Modify: `ios/Contracts/Sources/KlineTrainerPersistence/Internal/PendingTrainingRepositoryImpl.swift` (save/load `epoch_id`, `epoch_revision`)
- Modify: `ios/Contracts/Sources/KlineTrainerPersistence/Internal/ReviewArchiveRepositoryImpl.swift:114-127` (`loadMarkers` `(saved_drawings IS NOT NULL) AS has_saved` SQL projection)
- Modify: `ios/Contracts/Sources/KlineTrainerPersistence/Internal/PendingReplayRepositoryImpl.swift` (reuse existing `loadReplaySlotInfo(_:)` at `L98-101` + `saveReplay(_ db:, replay:, requireExistingRecord: Bool = false)`)
- Modify: `ios/Contracts/Tests/KlineTrainerPersistenceTests/{M01MatrixSyncGuardTests,UserVersionAssertionGuardTests,Migration0010Tests,AppDB0005MigrationTests,AppDBMigrationsTests,Migration0009Tests,ReviewArchiveMigrationTests,ReviewArchiveRepositoryTests,FeeSnapshotSanitizeTests,PendingReplayPersistenceTests,GoldenWavePersistenceRoundtripTests,PolylinePersistenceRoundtripTests,TrainingResetPortTests}.swift`

**Interfaces:**
- Consumes: `LedgerNumericBounds.openingCapitalMatches`, `TrainingRecord.withEpoch`, `PendingTraining.withEpoch`.
- Produces:
  - `Codable` conformance on `TrainingEpochStatus`, `TrainingEpochDetails`, `TrainingEpoch`; `TrainingRecord.epochId`, `TrainingRecord.epochRevision`, `TrainingRecord.withEpoch(id:revision:)` & same on `PendingTraining` with full stamped `Codable` encode/decode support (existing `init` signatures unchanged)
  - `AppDBMigrations.migrate(_ dbQueue: DatabaseQueue, upTo target: String? = nil) throws`
  - `AppDBMigrations.makeMigrator(isFreshDatabase: Bool? = nil) -> DatabaseMigrator` (backed by `NSLock`-guarded `@unchecked Sendable` `MigrationRunState` when `isFreshDatabase == nil`)
  - `ReviewArchiveRepositoryImpl.loadMarkers(_ db:)` projecting `(saved_drawings IS NOT NULL) AS has_saved` without loading full JSON blobs
  - `PendingReplayRepositoryImpl.loadReplaySlotInfo(_ db:) -> ReplaySlotInfo?` (reusing existing helper at `L98-101`, reading `?.recordId`) and `saveReplay(_ db:replay:requireExistingRecord:)`

- [ ] **Step 1: Write failing migration `0011` tests & update partial-migration/guard test anchors**

Create `AppDB0011EpochMigrationTests.swift` covering all Spec §6 item 1 scenarios (exact assertions):
1. `test_pristineFreshInstall_leavesSettingsEmptyAndAllowsMissingTotalCapital`: `AppDBMigrations.migrate(q)` leaves `settings` row count `== 0`, creates Epoch 1 (`epoch_number=1, initial_capital=1_000_000, status='active', ended_at IS NULL, revision=1`), `training_epoch_sequence` has `next_number == 2, allows_missing_total_capital == 1`, `PRAGMA user_version == 9`.
2. `test_untouchedV8EmptyUpgrade_disallowsMissingTotalCapitalAndPersistsCapital`: run `migrate(q, upTo: "0010_v1.13_drawing_default_style")` on fresh queue then call `migrate(q)` (simulating v8 → v9 upgrade with 0 records and 0 settings rows) → asserts `allows_missing_total_capital == 0`, direct persisted SQLite row `SELECT value FROM settings WHERE key = 'total_capital'` returns non-nil text parsing as `Double(raw) == 1_000_000` (not default-synthesized on absent row), AND numeric `SettingsDAOImpl.loadSettings(db).totalCapital == 1_000_000`.
3. `test_emptyUpgradeWithCustomInitialCapital500kOnly_persistsTotalCapital500k`, `test_legacyIntactChainMissingTotalCapital_backfillsCanonicalBalanceAndKeepsEpoch1Active`, and `test_legacyBankruptZeroBalanceChain_preservesZeroBalance`.
4. `test_legacyRecordsWithSubcentDriftOrGap_archivesEpoch1AndOpensEpoch2Active`: including `0.009` drift failing `1e-6`, `break` stopping canonical accumulation before gap, and missing `total_capital` taking `lastRecordEnding`.
5. `test_pendingTrainingMigration_keepsMatching100kAndClearsMismatched100k009Or1M`.
6. `test_triggersRejectNullEpochIdOnInsertAndUpdate`, `test_singleActiveUniqueIndex_rejectsSecondActiveEpochInsert`, and idempotency across repeated `migrate(q)`.
Add `Codable` JSON round trips for `TrainingEpochStatus`, `TrainingEpochDetails`, and `TrainingEpoch` PLUS `TrainingRecord` & `PendingTraining` backward-compat (absent `"epochId"`/`"epochRevision"` decoding to `nil`), stamped `JSONEncoder` → `JSONDecoder` round trips (`withEpoch(id: 2, revision: 3)` preserving `decoded.epochId == 2 && decoded.epochRevision == 3`), and non-mutating `.withEpoch` assertions to `TrainingEpochModelsTests.swift`. Update expected `"1.17"` → `"1.18"` across Swift/Python contract tests and `backend/tests/test_publish_bundle.py:84` (`{"contract_version": "1.16"}` → `{"contract_version": "1.17"}`) / `:257` (`contract_version="1.16"` → `contract_version="1.17"`), PLUS `M01MatrixSyncGuardTests.swift` (expecting `"1.18"`, `0011_v1.18_training_epochs`, `1.5`), `UserVersionAssertionGuardTests.swift` (exclude `TrainingSetSQLiteFixtureTests.swift` uv `== 2`, fail `!afterPartialMigrate && (value ?? 0) < 9` + bidirectional self-tests), `Migration0010Tests.swift` (upgrade test uses `migrate(q, upTo: "0010_v1.13_drawing_default_style")` + raw SQL column/row checks keeping `uv == 8`; fresh test checks `9`), `AppDB0005MigrationTests.swift` (replace manual `migrateTo0004` with `migrate(q, upTo: "0004_v1.6_session_key")`, terminal `9`, assert L69 overflow records archive into Epoch 1 + active Epoch 2), `AppDBMigrationsTests.swift` (table list + raw SQL inserts binding `epoch_id`), `FeeSnapshotSanitizeTests.swift` / `ReviewArchiveRepositoryTests.swift` (raw SQL inserts supply `epoch_id`), and `TrainingResetPortTests.swift` (`uv == 9`; `RecordRepositoryImpl.insertRecord` auto-binds `activeEpoch(db).id` so unstamped `seedRecord` stays green).

- [ ] **Step 2: Run contract, migration & guard suites to verify failure**

Run: `swift test --package-path ios/Contracts --filter "TrainingEpochModelsTests|ModelsTests|AppDB0011EpochMigrationTests|M01MatrixSyncGuardTests|UserVersionAssertionGuardTests|Migration0010Tests|AppDB0005MigrationTests"`
Expected: FAIL — missing `.withEpoch` / `AppDBMigrations.migrate` / `training_epochs` table / `user_version == 8 != 9` / `"1.17" != "1.18"` / M0.1 matrix unbumped.

- [ ] **Step 3: Implement `0011_v1.18_training_epochs`, `AppState` `Codable` epoch fields, `EpochRepositoryImpl.activeEpoch(db)`, atomic `"1.18"` cutover (Swift/Python/M0.1), and persistence column wiring**

- Add `Codable` conformance to `TrainingEpochStatus`, `TrainingEpochDetails`, and `TrainingEpoch` in `TrainingEpoch.swift`; add `public private(set) var epochId: Int64? = nil` & `public private(set) var epochRevision: Int64? = nil` plus `public func withEpoch(id epochId: Int64?, revision epochRevision: Int64? = nil)` to `TrainingRecord` and `PendingTraining` in `AppState.swift` without changing existing `init(...)` parameter lists (keep `AppState.swift` `< 495` LOC; add `case epochId, epochRevision` to `PendingTraining.CodingKeys` at `L189-193`, `decodeIfPresent(Int64.self, forKey: ...)` in `PendingTraining.init(from:)` at `L195-217`, AND `try c.encodeIfPresent(epochId, forKey: .epochId)` / `try c.encodeIfPresent(epochRevision, forKey: .epochRevision)` in `PendingTraining.encode(to:)` at `L219-237`).
- Atomically bump `CONTRACT_VERSION` to `"1.18"` in `Models.swift:7`, `backend/qmt_pilot_db.py:25` (updating negative publish fixtures `"1.16"` → `"1.17"` at `backend/tests/test_publish_bundle.py:84,257`), and `docs/governance/m01-schema-versioning-contract.md` matrix rows (`"1.18"`, `0011_v1.18_training_epochs`, Swift `1.5`) + bump note for A-class DDL/semantic bump so `test_frozen_contract_texts.py:322-346` and `M01MatrixSyncGuardTests` converge together alongside Swift model `1.5`.
- In `AppDBMigrations.swift`:
  - Add `migrate(_ dbQueue: DatabaseQueue, upTo target: String? = nil) throws` computing `let hasMigrationsTable = try db.tableExists("grdb_migrations")` and `let userVersion = try Int.fetchOne(db, sql: "PRAGMA user_version") ?? 0` separately before returning `!hasMigrationsTable && userVersion == 0` into `makeMigrator(isFreshDatabase:)`.
  - Keep backward-compatible `makeMigrator(isFreshDatabase: Bool? = nil)` with `NSLock`-protected `@unchecked Sendable` `MigrationRunState` for zero-arg callers.
  - Register `0011_v1.18_training_epochs` implementing Spec §3.2.1–§3.2.2 verbatim: `training_epochs`, `idx_training_epochs_single_active`, `training_epoch_sequence(id, next_number, allows_missing_total_capital)`, 3-branch backfill with `1e-6` chain check + `break` on first disconnect + finite overflow guard, `ALTER TABLE training_records/pending_training`, post-backfill `COUNT(*) WHERE epoch_id IS NULL == 0` check, `NOT NULL` insert/update triggers, 3 indexes, `PRAGMA user_version = 9`.
- Create initial `EpochRepositoryImpl.swift` implementing `activeEpoch(_ db:)` and `assertActiveEpoch(_ db:, id:)`, and update `RecordRepositoryImpl` (`rec.epochId ?? activeEpoch(db).id` + `'active'` status check + selecting `epoch_id`), `PendingTrainingRepositoryImpl`, `PendingReplayRepositoryImpl`, and `ReviewArchiveRepositoryImpl.loadMarkers`.

- [ ] **Step 4: Verify schema drift, backend contract tests & persistence tests pass**

Run:
```bash
bash scripts/check_app_schema_drift.sh && \
pytest backend/tests/test_frozen_contract_texts.py backend/tests/test_qmt_pilot_db.py backend/tests/test_publish_bundle.py && \
swift test --package-path ios/Contracts --filter "TrainingEpochModelsTests|ModelsTests|RenderStateBuilderTests|CycleFibTimeRulerIntegrationTests|AppDB0011EpochMigrationTests|M01MatrixSyncGuardTests|UserVersionAssertionGuardTests|Migration0010Tests|AppDB0005MigrationTests|AppDBMigrationsTests|Migration0009Tests|ReviewArchiveMigrationTests|ReviewArchiveRepositoryTests|FeeSnapshotSanitizeTests|TrainingResetPortTests|PendingReplayPersistenceTests|GoldenWavePersistenceRoundtripTests|PolylinePersistenceRoundtripTests"
```
Expected: `check_app_schema_drift.sh`, Python `pytest`, and all targeted Swift suites PASS (0 failures).

- [ ] **Step 5: Commit Task 2**

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/Models/TrainingEpoch.swift \
  ios/Contracts/Sources/KlineTrainerContracts/AppState.swift \
  ios/Contracts/Sources/KlineTrainerContracts/Models/Models.swift \
  backend/qmt_pilot_db.py backend/tests/ docs/governance/m01-schema-versioning-contract.md \
  ios/Contracts/Sources/KlineTrainerPersistence/ \
  ios/Contracts/Tests/KlineTrainerContractsTests/ \
  ios/Contracts/Tests/KlineTrainerPersistenceTests/
git commit -m "feat(persistence): add 0011_v1.18_training_epochs migration (user_version 9) and cut over AppState/CONTRACT_VERSION to 1.18"
```

---

### Task 3: `EpochRepositoryImpl`, Atomic T1–T4 Transactions, Coordinator/Settings/DebugSeed, `InMemoryAppLedger` & M0.4 Gate 1/2 (`[R8 #3]`)

**Files:**
- Create: `ios/Contracts/Sources/KlineTrainerPersistence/DefaultAppDB+EpochRepository.swift`
- Create: `ios/Contracts/Sources/KlineTrainerContracts/PreviewFakes/InMemoryAppLedger.swift`
- Create: `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator+Epochs.swift`
- Create: `scripts/check_p4_apperror_gate.sh`
- Create: `tests/scripts/test-check-p4-apperror-gate.sh`
- Create: `docs/acceptance/feat-training-epoch-archive-m04.md`
- Create: `ios/Contracts/Tests/KlineTrainerPersistenceTests/{EpochRepositoryTests.swift,EpochLedgerIntegrationTests.swift}`
- Modify: `ios/Contracts/Sources/KlineTrainerPersistence/Internal/EpochRepositoryImpl.swift` (extend Task 2 slice with T1–T4, snapshots, statistics, CRUD)
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Persistence/TrainingResetPort.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Settings/SettingsStore.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/PreviewFakes/InMemoryFakes.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerPersistence/DefaultAppDB.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerPersistence/AppContainer.swift` (`L9`: widen `public let db: any AppDB` to `any AppDB & EpochRepository & TrainingResetPort`)
- Modify: `ios/Contracts/Sources/KlineTrainerPersistence/Internal/{RecordRepositoryImpl.swift,PendingTrainingRepositoryImpl.swift,PendingReplayRepositoryImpl.swift}`
- Modify: `ios/Contracts/Sources/KlineTrainerPersistence/DebugFixtures/AppContainer+DebugSeed.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/{PersistenceIntegrationFixtures.swift,SettingsStoreProductionTests.swift,TrainingSessionPersistenceTests.swift,TrainingSessionCoordinatorConstructionTests.swift,InMemoryDBFakesTests.swift}`
- Modify: `ios/Contracts/Tests/KlineTrainerPersistenceTests/{SessionFinalizationPortTests,TrainingResetPortTests,CoordinatorCapitalIntegrationTests,CoordinatorLossyPreserveTests,CoordinatorDiskEvictionRedlineTests,AppContainerDebugSeedTests,PendingReplayPersistenceTests}.swift`

**Interfaces:**
- Consumes: `EpochRepository`, `TrainingEpoch*`, `LedgerNumericBounds`, `0011` schema tables.
- Produces:
  - `TrainingResetPort.updateInitialCapitalAndResetTrainingProgress(toCapital: Double) throws` (required requirement; no silent fallback extension)
  - `SettingsStore.serializeLedgerMutation(_ operation: @escaping @Sendable () throws -> Double) async throws`
  - `SettingsStore.updateInitialCapitalAndReset(to capital: Double) async throws` (single atomic port call queued on `pendingMutations`)
  - `InMemoryAppLedger` (`@unchecked Sendable` + `NSLock`) + `InMemoryRecordRepository: EpochRepository` + `InMemorySessionFinalizationPort: EpochRepository`
  - `DefaultAppDB: EpochRepository` (methods in `DefaultAppDB+EpochRepository.swift`, helpers in `EpochRepositoryImpl.swift`)

- [ ] **Step 1: Write failing `EpochRepositoryTests`, `EpochLedgerIntegrationTests`, Gate 2 self-tests, and update existing persistence integration fixtures**

- Create `EpochRepositoryTests.swift` testing T1–T4 & concrete M0.4 Gate 1 runtime failure-injection matrix (`#expect(throws: AppError...)` — every row documented with `API × failure-mode × concrete runtime injection × expected AppError` in `docs/acceptance/feat-training-epoch-archive-m04.md`):
  - `DefaultAppDB.init(dbPath:)`: **grandparent regular file** (`blocker/nested/app.sqlite` where immediate parent `blocker/nested` does not exist → `ensureParentDirectory` invokes `FileManager.createDirectory` and fails with Foundation error) → `.persistence(.ioError("io_error"))` (`PersistenceErrorMapping.swift:43-48`); **immediate parent regular file** (`blocker/app.sqlite` where `fileExists(atPath: parent.path) == true` skips `createDirectory` and hits SQLite `SQLITE_CANTOPEN`) → `.persistence(.ioError("sqlite_cantopen"))` (`PersistenceErrorMapping.swift:19-24`); corrupt non-SQLite file bytes → `SQLITE_NOTADB` → `.persistence(.dbCorrupted)`; SQLite `SQLITE_FULL` boundary (`PersistenceErrorMapping.translate(DatabaseError(resultCode: .SQLITE_FULL)) == .persistence(.diskFull)` — clarifying Foundation out-of-space is `.ioError` per `PersistenceErrorMapping.swift:26-27,43-48` — PLUS invoking `DefaultAppDB(dbPath: dbURL, prepareDatabaseHook: { db in try db.execute(sql: "PRAGMA max_page_count = 1") })` so the cap runs inside `init`'s own GRDB `prepareDatabase` connection BEFORE migration writes and fails cleanly with exact `.persistence(.diskFull)`);
  - All 10 `EpochRepository` methods (`listEpochs`, `activeEpoch`, `activeBalance`, `listRecords(epochId:limit:)`, `statistics(epochId:)`, `loadLedgerSnapshot`, `loadLedgerSnapshotIgnoringPending`, `updateEpochMetadata`, `deleteArchivedEpoch`, `repairActiveEpochPreservingSettings`): corrupt/missing active epoch row or missing `total_capital` with `allows_missing_total_capital == 0` → `.persistence(.dbCorrupted)`; `DROP TABLE` → `.persistence(.ioError(...))` (and `BEFORE DELETE` `RAISE(ABORT)` trigger on write `deleteArchivedEpoch` → `.persistence(.ioError(...))`); non-existent/active delete or `> 30` / `> 120` metadata → `.internalError(...)`;
  - All 5 `RecordRepository` methods (`insertRecord`, `listRecords(limit:)`, `loadRecordBundle(id:)`, `statistics()`, `loadTradeOperations(recordIds:)`): `loadRecordBundle(id:)` missing record ID → **`.persistence(.dbCorrupted)`** (`RecordRepositoryImpl.swift:108-115`); `insertRecord` into `'archived'` epoch → `.internalError(...)`; corrupt column or dropped table → `.persistence(.dbCorrupted)` / `.persistence(.ioError(...))`;
  - `SessionFinalizationPort.finalizeSession`: `SQLITE_FULL` (`SessionFinalizationPortTests:104-115` updated from `#expect(throws: (any Error).self)` to explicit `#expect(throws: AppError.persistence(.diskFull))`) → `.persistence(.diskFull)`, bankrupt `0` → `.trade(.insufficientCash)`, corrupt/missing `total_capital` → `.persistence(.dbCorrupted)`, stale/unbound epoch → `.internalError(...)`;
  - 3 `PendingTrainingRepository` + 5 `PendingReplayRepository` + `clearPendingSlots(matchingFilename:)`: corrupt Base64/JSON → `.persistence(.dbCorrupted)`; orphan `saveReplay(requireExistingRecord: true)` → `.internalError(...)`; dropped `pending_*` table → `.persistence(.ioError(...))`;
  - All 10 `ReviewArchiveRepository` methods: malformed JSON on `loadArchive`/`loadWorking`/`loadSaved`/`loadSavedLossy` → `.persistence(.dbCorrupted)`; read-only **`loadMarkers()`** (uses SQL `(saved_drawings IS NOT NULL)` projection so malformed JSON does NOT fail SQL) & `reviewMarker(recordId:)` injected via **`DROP TABLE review_archive`** → `.persistence(.ioError(...))`; write methods (`saveWorking`, `commitSaved`, `clearWorking`, `clearSaved`) injected via `DROP TABLE review_archive` / `BEFORE INSERT/UPDATE/DELETE` `RAISE(ABORT)` trigger → `.persistence(.ioError(...))`;
  - 4 `SettingsDAO` (`loadSettings`, `saveSettings`, `resetCapital`, `repairAllToDefaults`) & 2 `TrainingResetPort` (`resetAllTrainingProgress`, `updateInitialCapitalAndResetTrainingProgress`): corrupt value → `.persistence(.dbCorrupted)`, invalid capital → `.internalError(...)`, dropped table / write trigger → `.persistence(.ioError(...))`;
  - 3 `AcceptanceJournalDAO` (`upsert`, `listByState`, `deleteByIdLease`): dropped `download_acceptance_journal` table (`ios/sql/app_schema_v1.sql:71`) → `.persistence(.ioError(...))`;
  - `SettingsStore.{serializeLedgerMutation, updateInitialCapitalAndReset}`: `CancellationError` passthrough, `AppError` passthrough, foreign non-`AppError` → **`.persistence(.ioError(...))`** (per Spec `L627`), port `AppError` → exact rethrow + atomic rollback; plus:
  - `allows_missing_total_capital == 1` vs `== 0` & record/`revision > 1`/epoch >= 2 missing `total_capital` throwing `.dbCorrupted`;
  - `loadLedgerSnapshot()` validates any **present** single `id = 1` `pending_training` row via `PendingTrainingRepositoryImpl.loadPending(db)` (in `InMemoryRecordRepository`: decoded pending check — explicitly overriding Spec §3.3 `L383` for that single row so a **present, unreadable `pending_training` row** throws `.dbCorrupted` while an absent row returns `nil`), reads `pending_replay` lightweight via `PendingReplayRepositoryImpl.loadReplaySlotInfo(db)?.recordId` (`L98-101`), projects `reviewMarkers` via `IS NOT NULL`, and keeps `probeActiveEpoch()` returning `.valid` on clean ledger (so Task 5 `AppRouter.performLoadHome()` falls back to usable cache + `"开始训练"` even when `pending_training` is present but unreadable);
  - `finalizeSession`: idempotent replay reads strict SQL `total_capital`, clears matching `pending` only, rejects deleted/stale/cross-epoch/revision/unbound settlements even at same opening capital, rejects bankrupt `<= 0` with `.trade(.insufficientCash)`, applies `openingCapitalMatches` (`1e-6`), and blocks `insertRecord` into `'archived'` epoch;
  - `resetAllTrainingProgress` (0-record in-place `revision += 1` vs non-empty archival + monotonic sequence after tail delete), `updateInitialCapitalAndResetTrainingProgress` atomic rollback, `resetCapital` & `repairActiveEpochPreservingSettings` (in-lock `activeEpoch` recheck, preserves custom `initial_capital`/rates/URL, deletes 0-record corrupted active rows without empty archives);
  - `deleteArchivedEpoch` cascade + `test_deleteArchivedEpoch_midCascadeFailureRollsBackCompletely` (seed rows across ALL **6** tables in T3 — `pending_replay`, `review_archive`, `drawings`, `trade_operations`, `training_records`, `training_epochs` — install temporary SQLite `BEFORE DELETE ON training_epochs` trigger calling `RAISE(ABORT, 'inject')`, assert throw, drop trigger, assert all 6 tables' row counts & `training_epoch_sequence.next_number` remain unchanged) + `saveReplay(requireExistingRecord: true)` orphan rejection + corrupt `pending_replay` JSON ignored by `loadLedgerSnapshot().auxiliary`.
- Create `EpochLedgerIntegrationTests.swift` (strictly Persistence + Coordinator + SettingsStore scope — `AppRouter`/analytics SQLite loop belongs in Task 5 `AppRouterSQLiteIntegrationTests.swift`) testing real SQLite `DefaultAppDB` + `AppContainer.seedDebugFixtures` + `resumePending()` + `finalize()` + `resetAllTrainingProgress` + `listEpochs`/`listRecords(epochId:)` + `deleteArchivedEpoch` cascade + deterministic SQLite-confirmed concurrent overlap proof `test_realSQLite_concurrentSnapshotReadAndArchiveDeleteIsolation` exercising **public** `loadLedgerSnapshot()` and `deleteArchivedEpoch(id:)` across two `DefaultAppDB` instances on the same file:
  - Seed archived Epoch 1 (rows in all 6 tables) + active Epoch 2 on `dbURL`;
  - Construct `readerDB = try DefaultAppDB(dbPath: dbURL, onLedgerSnapshotAfterFirstQuery: { readMidSnapshot.signal(); writerContended.wait() })` (immutable `let` hook fired inside **public** `readerDB.loadLedgerSnapshot()`'s single `performRead` transaction immediately after `listEpochs(db)` acquires SQLite SHARED lock and before `activeEpoch`/`activeRecords`/`activeStatistics`/`allRecords`/`auxiliary` run);
  - Construct `writerDB = try DefaultAppDB(dbPath: dbURL, busyCallback: { attempt in if attempt == 0 { busyInvoked.setTrue(); writerContended.signal() }; Thread.sleep(forTimeInterval: 0.005); return attempt < 400 })` (`Sendable` atomic/locked flag `busyInvoked`);
  - Thread A calls **public** `try readerDB.loadLedgerSnapshot()`; Main waits for `readMidSnapshot` (Thread A holds live SQLite SHARED lock mid-snapshot);
  - Main spawns Thread B calling **public** `try writerDB.deleteArchivedEpoch(id: epoch1.id)` (delete sweeps all 6 tables and hits SQLite `COMMIT` lock contention, **deterministically triggering `busyCallback(0)` → `writerContended.signal()` → releasing Thread A** after real write/read overlap);
  - Join Thread A & Thread B;
  - Assert `busyInvoked.value == true` (SQLite itself proved concurrent lock contention), zero thrown errors on either thread, Thread A's public `loadLedgerSnapshot()` result is wholly **pre-delete** (`epochs.count == 2`, Epoch 1 + its records intact with zero torn reads), and a post-join public `try readerDB.loadLedgerSnapshot()` is wholly **post-delete** (`epochs.count == 1`, active Epoch 2 records & balance untouched, 0 orphaned rows for Epoch 1 across all 6 tables).
- Create `tests/scripts/test-check-p4-apperror-gate.sh` mirroring `test-check-p1-apperror-gate.sh` (clean PASS, bare `throw`, bare-variable bypass, inline comment bypass, public raw `try`, out-of-window raw `try` >10 lines FAIL).
- Update `PersistenceIntegrationFixtures.swift` (`L9-52`: both `PIFixtures.makeCoordinator(capital:)` at `L9-27` and `PIFixtures.makeProvenanceCoordinator(...)` at `L30-52` create a shared `InMemoryAppLedger(initialCapital: capital)`/`(initialCapital: 50_000)` backing `InMemoryRecordRepository`, `InMemoryPendingTrainingRepository`, and `InMemorySessionFinalizationPort`), `SessionFinalizationPortTests.swift` (both `SessionFinalizationPortTests` `L11-134` with `50_000` reset, `"SK-B"` opening `51_000`, `L104-115` `#expect(throws: AppError.persistence(.diskFull))`, AND `SessionFinalizationCapitalTests` `L139-245`: `setUp` resets DB to `100_000`, helper builders `L153-172` stamp active `(id, revision)`, and `test_stale_retry_after_newer_session_keeps_newer_capital` `L200-206` rebases `k2` opening to `110_000` (`profit: 20_000` → ending `130_000`) while keeping stale `k1` retry returning `130_000` & DB `130_000`), `ios/Contracts/Tests/KlineTrainerContractsTests/SettingsStoreProductionTests.swift` (`FakeTrainingResetPort` at `L348-357` + atomic rollback + `serializeLedgerMutation`), `CoordinatorCapitalIntegrationTests.swift`, `CoordinatorLossyPreserveTests.swift` (preserve `L381-416` cross-record `draw_uuid` dedup with `.withEpoch` & `100_000`), `CoordinatorDiskEvictionRedlineTests.swift` (BOTH `L46-112, 137-158` persisting `settings.total_capital = 100_000` alongside `seedRecord` AND `L441, 756` binding shared `InMemoryAppLedger(initialCapital: 100_000)` + stamping `.withEpoch(id: 1, revision: 1)`), `TrainingSessionCoordinatorConstructionTests.swift` (`L220-315`: bind shared `InMemoryAppLedger(initialCapital: 100_000)` and stamp `Self.pending(...)` via `.withEpoch(id: 1, revision: 1)`), `TrainingSessionPersistenceTests.swift` (audit **all** `PendingTraining` builders: `L296-342, 443-468, 487-689, 701-841` at `100_000` + `.withEpoch(id: active.id, revision: active.revision)`; `L901-952` `negativeCashCoordinator` on shared `InMemoryAppLedger(initialCapital: 3)` + `.withEpoch(id: active.id, revision: active.revision)`; and `L1144-1180` `finalize_retry_after_committed_returns_same_id` exercising the post-commit idempotent retry directly at the `SessionFinalizationPort` boundary after seeding matching pending so strict `resumePending()` balance/epoch checks stay unweakened), `InMemoryDBFakesTests.swift` (`L435-525`: migrate all 4 `InMemorySessionFinalizationPort` tests onto shared `InMemoryAppLedger` stamped `.withEpoch` at canonical `100_000` opening/`100_100` `SK-B`, aligned/unrelated `sessionKey` pending protection intact), `AppContainerDebugSeedTests.swift`, and `PendingReplayPersistenceTests.swift`.

- [ ] **Step 2: Run Gate 2 script self-test & failing persistence tests**

Run: `swift test --package-path ios/Contracts --filter "EpochRepositoryTests|EpochLedgerIntegrationTests|SessionFinalizationPortTests|SettingsStoreProductionTests|CoordinatorLossyPreserveTests|CoordinatorDiskEvictionRedlineTests|TrainingSessionCoordinatorConstructionTests|TrainingSessionPersistenceTests|InMemoryDBFakesTests|AppContainerDebugSeedTests"`
Expected: FAIL — missing `EpochRepositoryImpl`, `InMemoryAppLedger`, `updateInitialCapitalAndResetTrainingProgress`, etc.

- [ ] **Step 3: Implement `EpochRepositoryImpl`, `DefaultAppDB` T1–T2 + M0.4 Gate 2 `[R8 #3]` fixes, `SettingsStore`, `Coordinator`, `DebugSeed`, `InMemoryAppLedger`, and Gate 1/2 artifacts**

- Implement `EpochRepositoryImpl.swift` (reusing existing `PendingReplayRepositoryImpl.loadReplaySlotInfo(db)?.recordId` from `L98-101` inside `loadLedgerSnapshot(_ db:, validatePending: Bool = true, afterFirstQuery: (@Sendable () -> Void)? = nil)` and validating any present `pending_training` row only when `validatePending == true`, executing `listEpochs(db)` first and invoking `afterFirstQuery?()` before reading remaining tables in the same transaction) and `DefaultAppDB+EpochRepository.swift` per Spec §3.3–§3.4 (all 10 methods incl. `loadLedgerSnapshotIgnoringPending()` wrapped in `DefaultAppDB`'s `internal func performRead`/`performWrite` using `PersistenceErrorMapping.translate(error)`). On `DefaultAppDB` (`Sendable`), add **immutable** `private let onLedgerSnapshotAfterFirstQuery: (@Sendable () -> Void)?` (zero mutable stored properties) and `internal init(dbPath: URL, prepareDatabaseHook: (@Sendable (Database) throws -> Void)? = nil, busyCallback: (@Sendable (Int) -> Bool)? = nil, onLedgerSnapshotAfterFirstQuery: (@Sendable () -> Void)? = nil) throws` passing `prepareDatabaseHook` and `.callback { busyCallback($0) }` into `openDatabase(...)` with `public convenience init(dbPath: URL) throws` delegating all hooks as `nil` (ensure `check_p4_apperror_gate.sh` Rule 2 matches `public (convenience )?(func|init)`).
- **`[R8 #3]` Fix exact M0.4 Gate 2 compliance across ALL 7 audited persistence files (`DefaultAppDB.swift`, `DefaultAppDB+EpochRepository.swift`, `EpochRepositoryImpl.swift`, `SettingsDAOImpl.swift`, `PendingReplayRepositoryImpl.swift`, `PendingTrainingRepositoryImpl.swift`, `RecordRepositoryImpl.swift`)**:
  - `DefaultAppDB.swift`: declare `internal func performRead` & `internal func performWrite` (shared with `DefaultAppDB+EpochRepository.swift`), extract `FileManager.default.createDirectory` (`L26`) into a `<= 8`-line private `ensureParentDirectory(at:)` helper called by `openDatabase(path:)` within Rule 3's ±10-line window, and route ALL public methods — **explicitly including all `ReviewArchiveRepository` methods at `L256-317`** plus existing `L42/59/248` — through `performRead`/`performWrite` with single-line `throw (error as? AppError) ?? PersistenceErrorMapping.translate(error)` (zero bare `throw e` / `throw appErr` and zero raw `try` in public funcs/init).
  - `PendingTrainingRepositoryImpl.swift:66-68` & `PendingReplayRepositoryImpl.swift:65-69`: replace bare `throw appErr` with single-line `throw (error as? AppError) ?? AppError.persistence(.dbCorrupted)`.
  - `RecordRepositoryImpl.swift:295-317` (`DrawingStyle.init(from:)`): extract short private helper `private static func decodeStyleContainer(_ decoder: Decoder) throws -> KeyedDecodingContainer<CodingKeys>` whose entire body is within `<= 6` lines (`do { return try decoder.container(keyedBy: CodingKeys.self) } catch { throw PersistenceErrorMapping.translate(error) }`) so Rule 3 (±10 lines of `try decoder.container(...)`) passes strictly with zero gate weakening.
  - Create `scripts/check_p4_apperror_gate.sh` (matching `public (convenience )?(func|init)` in Rule 2 and checking all 7 files against Rules 1–3) & write the complete `API × documented failure-mode × concrete runtime injection × expected AppError case × test name` matrix in `docs/acceptance/feat-training-epoch-archive-m04.md` matching `docs/governance/m04-apperror-translation-gate.md:15-21` across every boundary enumerated in Step 1 (`DefaultAppDB.init(dbPath:)` grandparent-file `.ioError("io_error")` vs immediate-parent-file `.ioError("sqlite_cantopen")` vs `prepareDatabaseHook` `PRAGMA max_page_count = 1` `.diskFull`, all 10 `EpochRepository`, all 5 `RecordRepository` incl. `loadRecordBundle` missing id → `.dbCorrupted`, `finalizeSession`, 3 `PendingTrainingRepository` + 5 `PendingReplayRepository` + `clearPendingSlots`, all 10 `ReviewArchiveRepository` incl. `loadMarkers()` `DROP TABLE review_archive` vs write abort triggers, 4 `SettingsDAO` + 2 `TrainingResetPort`, 3 `AcceptanceJournalDAO` via `DROP TABLE download_acceptance_journal`, `SettingsStore` foreign error → `.persistence(.ioError(...))`).
- Update `TrainingResetPort`, `SettingsStore`, `TrainingSessionCoordinator` (split epoch/balance start & finalize helpers into `TrainingSessionCoordinator+Epochs.swift` `< 100` LOC so `TrainingSessionCoordinator.swift` stays `< 500` LOC; use `repo.activeBalance()`, `activeEpochId/Revision`, `openingCapitalMatches`, `.trade(.insufficientCash)`), `AppContainer.swift:9` (`public let db: any AppDB & EpochRepository & TrainingResetPort`) + `AppContainer+DebugSeed` (`db: any AppDB & EpochRepository & TrainingResetPort`, `resetAllTrainingProgress(toCapital: 100_000)` + aligned timestamps `>= active.startedAt` + `finalizeSession` + matching `pending` so `AppContainerDebugSeedTests.swift:89,116,161,178` compiles untouched), and `InMemoryAppLedger` / `InMemoryFakes.swift`.

- [ ] **Step 4: Run Gate 2 scripts & all persistence/store/coordinator tests**

Run: `bash scripts/check_p4_apperror_gate.sh && bash tests/scripts/test-check-p4-apperror-gate.sh && swift test --package-path ios/Contracts --filter "EpochRepositoryTests|EpochLedgerIntegrationTests|SessionFinalizationPortTests|TrainingResetPortTests|SettingsStoreProductionTests|AppContainerTests|CoordinatorCapitalIntegrationTests|CoordinatorLossyPreserveTests|CoordinatorDiskEvictionRedlineTests|TrainingSessionCoordinatorConstructionTests|TrainingSessionPersistenceTests|AppContainerDebugSeedTests|PendingReplayPersistenceTests|InMemoryDBFakesTests"`
Expected: `OK:` from both shell scripts, all Swift test suites PASS.

- [ ] **Step 5: Commit Task 3**

```bash
git add scripts/check_p4_apperror_gate.sh tests/scripts/test-check-p4-apperror-gate.sh docs/acceptance/feat-training-epoch-archive-m04.md \
  ios/Contracts/Sources/ ios/Contracts/Tests/
git commit -m "feat(ledger): implement EpochRepository, atomic T1-T4 transactions, InMemoryAppLedger, and M0.4 gates"
```

---

### Task 4: Foundation-Only Pure Engines (`AnalyticsEpochModels`, `AnalyticsCareerEngine`, `AnalyticsContent`, `EpochArchiveContent`, `HomeContent`)

**Files:**
- Create: `ios/Contracts/Sources/KlineTrainerContracts/UI/AnalyticsEpochModels.swift`
- Create: `ios/Contracts/Sources/KlineTrainerContracts/UI/AnalyticsCareerEngine.swift`
- Create: `ios/Contracts/Sources/KlineTrainerContracts/UI/EpochArchiveContent.swift`
- Create: `ios/Contracts/Tests/KlineTrainerContractsTests/UI/{AnalyticsEpochCareerTests.swift,EpochArchiveContentTests.swift}`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/AnalyticsContent.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/HomeContent.swift`

**Interfaces:**
- Consumes: `TrainingEpoch`, `TrainingRecord`, `TradeOperation`, `ReviewMarker`, `ProfitSign`, `AnalyticsTradeDiagnostics`.
- Produces:
  - `AnalyticsScope` (`.activeEpoch`, `.epoch(Int64)`, `.career`), `AnalyticsEquityMode` (`.capital`, `.normalizedNAV`), `AnalyticsBuildOptions` (3 params, defaults), `AnalyticsContent.hasAuthoritativeHero: Bool`
  - `AnalyticsContent.build(records:opsByRecordId:range:reviewMarkers:)` (4-param compat) + `AnalyticsContent.build(records:opsByRecordId:range:reviewMarkers:options:)` (5 params)
  - `EpochArchiveContent`, `EpochSummaryRow`, `EpochSessionRow`
  - `HomeContentOptions` (adding `activeEpochTitle: String? = nil`, `archivedEpochCount: Int = 0`), `HomeContent.{configuredCapital, activeEpochBadgeText, archivedEpochCount, hasArchivedEpochs, isCapitalExhausted}`

- [ ] **Step 1: Write failing Foundation-only engine tests**

Create `AnalyticsEpochCareerTests.swift` and `EpochArchiveContentTests.swift` testing:
- Single-epoch `.all` Hero parity within `1e-6` with `HomeContent`, same-second `id ASC` deterministic ordering, `.greatestFiniteMagnitude` overflow sample dropped safely without `NaN`, and all-filtered epoch with `epochInitialCapital > 0` + `authoritativeBalance >= 0` populating `hasAuthoritativeHero == true` + exact Hero totals.
- `.normalizedNAV` career mode: baseline `1.00`, compounded multiplier `max(0, 1 + returnRate)` clamped at `1e12`, return-rate payoff ratio (`abs(avgLossRate) > 0`), `"局均收益"`, Card 4 pre-early-return per-session FIFO over all `record.id != nil` even when all `returnRate`/`maxDrawdown` are corrupt (preserving monetary `grossProfit`), zero `+`/`-` signs in every formatted string.
- `HomeContent`: numeric `configuredCapital`, `isCapitalExhausted == true` only when `configuredCapital <= 0 && !hasConfigError`, 0-record bankrupt state renders `¥ 0.00` / `0.00%` in `.neutral` color.
- `EpochArchiveContent`: active vs archived date subtitles, `customName` vs default `"第 N 期"`, unsigned summary values, `canDelete == !isActive`, zero `pending_*` dependency.

- [ ] **Step 2: Run engine tests to verify failure**

Run: `swift test --package-path ios/Contracts --filter "AnalyticsEpochCareerTests|EpochArchiveContentTests"`
Expected: FAIL compilation — missing `AnalyticsScope`, `AnalyticsBuildOptions`, `EpochArchiveContent`, `configuredCapital`.

- [ ] **Step 3: Implement pure Foundation engines within `< 500` LOC per file**

Implement `AnalyticsEpochModels.swift`, `AnalyticsCareerEngine.swift` (housing both `.normalizedNAV` career helpers and `.capital` overflow/authoritative-Hero helpers so `AnalyticsContent.swift` stays `< 495` LOC), `EpochArchiveContent.swift`, and update `AnalyticsContent.swift` + `HomeContent.swift` strictly importing `Foundation` only with zero `!`.

- [ ] **Step 4: Run pure-logic tests to verify pass**

Run: `swift test --package-path ios/Contracts --filter "AnalyticsEpochCareerTests|EpochArchiveContentTests|HomeSparklineTests|AnalyticsContentTests|HomeContentTests"`
Expected: PASS (0 failures).

- [ ] **Step 5: Commit Task 4**

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/UI/{AnalyticsEpochModels,AnalyticsCareerEngine,EpochArchiveContent,AnalyticsContent,HomeContent}.swift \
  ios/Contracts/Tests/KlineTrainerContractsTests/UI/{AnalyticsEpochCareerTests,EpochArchiveContentTests}.swift
git commit -m "feat(analytics): add Foundation-only epoch/career analytics and archive summary engines"
```

---

### Task 5: `AppRouter` 5-State Machine, Tokenized Teardown, Generation Reload & Alert Guards (`[R8 #4]`, `[R8 #5]`)

**Files:**
- Create: `ios/Contracts/Sources/KlineTrainerContracts/App/AppRouter+Epochs.swift`
- Create: `ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingView+Teardown.swift`
- Create: `ios/Contracts/Tests/KlineTrainerContractsTests/App/AppRouterEpochsTests.swift`
- Create: `ios/Contracts/Tests/KlineTrainerPersistenceTests/AppRouterSQLiteIntegrationTests.swift` (Spec `L714` real-SQLite `AppRouter` end-to-end loop: `seedDebugFixtures` → `loadHome()` → `resumePending()` → `finalize()` → reset → `openAnalytics(initialScope:)` / `selectAnalyticsScope(.epoch(id))` / `.career` → `deleteArchivedEpoch(id:)` + real-DB unreadable-`pending_training` escape route)
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/App/AppRouter.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/App/AppRouter+Analytics.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/App/AppRootView.swift` (Task 5 updates all 3 router touchpoints: `.training` `teardownHooks`, `handleNavPathChange` delegating to `AppNavigationPathReducer.handlePathChange` + binding `navPath = $0`, and `.settlement` dismiss guards; analytics/archive/recovery UI deferred to Task 6)
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/HistoryDialogPresentation.swift` (`AppNavigationPathReducer.handlePathChange(_:router:reconcile:)`)
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingView.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/AppRouterTests.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Render/FinalizeFailureAlertSourceGuardTests.swift:450-505`

**Interfaces:**
- Consumes: `EpochRepository`, `InMemoryAppLedger`, `AnalyticsBuildOptions`, `TrainingSessionLifecycle`.
- Produces:
  - `AppRouter.OperationPhase` (`.idle`, `.launchingSession`, `.activeSession`, `.finishingSession`, `.mutatingEpoch`)
  - `HomeLoadOutcome` (`.committed`, `.superseded`), `ActiveEpochProbeResult`
  - `TrainingTeardownHooks` (`beginTeardown`, `cancelTeardown`, `completeExit`, `handleSessionEnded`, `presentReplaySettlement`, static `.noop`) passed as 5th defaulted parameter to `TrainingView.init`
  - `@MainActor internal func transitionToIdleAndRefreshAnalyticsIfNeeded()`
  - `AppRouter` public actions: `openAnalytics(initialScope:)`, `openArchiveHistory()`, `selectAnalyticsScope(_:)`, `selectAnalyticsRange(_:)`, `updateEpochMetadata(id:customName:note:)`, `deleteArchivedEpoch(id:)`, `resetAllProgressAndReload()`, `updateInitialCapitalAndResetAndReload(_:)`, `forceResetSettingsAndReload()`, `confirmSettlement()`, `@discardableResult abortTrainingFromExternalPop() async -> Bool`

- [ ] **Step 1: Write failing `AppRouterEpochsTests`, `AppRouterSQLiteIntegrationTests` & update `AppRouterTests` / `FinalizeFailureAlertSourceGuardTests`**

- Create `AppRouterEpochsTests.swift` testing all Spec §6 item 2 `AppRouter` invariants PLUS explicit R8 #4 coverage:
  - Active epoch asset/history isolation, save-only initial capital isolation, reset rollover;
  - Present-but-unreadable `pending_training` row end-to-end escape route + single-transaction recovery + Home/Analytics active `.all` parity (and mirror real-SQLite test in `AppRouterSQLiteIntegrationTests.swift`): cold-seed active Epoch 1 (`initialCapital = 100_000`, 1 active record `+5_000`, balance `105_000`), a **different save-only `settings.initialCapital = 200_000`**, usable cache (`availableCacheCount == 1`), and a persisted corrupt `pending_training` row provably failing `loadPending()`; keep strict `loadLedgerSnapshot()` error `.dbCorrupted` while recovering via single-transaction `loadLedgerSnapshotIgnoringPending()` when `probeActiveEpoch() == .valid(activeEpoch)`; run `await router.loadHome()` → assert `probeActiveEpoch() == .valid`, `hasEpochCorruption == false`, `homeContent.configuredCapital == 105_000`, `homeContent.initialCapitalShort == "10万"`, `homeContent.capitalDeltaText` (`¥ 5,000.00`) & `homeContent.cumulativeReturnRateText` (`5.00%`) derived from `activeEpoch.initialCapital = 100_000`, NOT save-only `200_000`, `homeContent.availableCacheCount == 1`, `homeContent.hasCachedSets == true`, `homeContent.isResuming == false`, `homeContent.shouldShowEmptyCacheGuide == false`, and `homeContent.primaryActionLabel == "开始训练"` (`HomeContent.swift:110, 146` & `HomeView.swift:218-226`); THEN call **`router.openAnalytics(initialScope: .active)`** and assert **100% Home/Analytics active `.all` parity** (`router.analyticsScope == .active`, `router.analyticsContent.overview.range == .all`, `router.analyticsContent.overview.sessionCount == 1`, `router.analyticsContent.overview.totalProfitText == router.homeContent.capitalDeltaText`, `router.analyticsContent.overview.cumReturnRateText == router.homeContent.cumulativeReturnRateText` (`"5.00%"`), `router.analyticsContent.overview.totalProfitSign == .positive`); then call `router.dismissAnalytics()` and invoke **`await router.startTraining()`** asserting **`router.activeTraining != nil && router.operationPhase == .activeSession`**;
  - `homeLoadGeneration` dropping stale `loadHome()`; `ActiveEpochProbeResult` (`SQLITE_ERROR` rawValue 1 -> `.otherError`, corrupt active row -> `hasEpochCorruption = true`);
  - Branch 2 repair: `.superseded` pre-repair reload NEVER triggers `repairActiveEpochPreservingSettings()`; genuine `hasEpochCorruption` preserves `commissionRate`/`backendBaseURL` and requires `postOutcome == .committed`;
  - Full `OperationPhase` FSM & token lifecycle: throw keeps `.activeSession` after `cancelSessionTeardown`; `.cannotPreserve`/`.notApplicable` exit branches release token back to `.activeSession`; **observable bound `navPath` restoration on rejected external pop**: start from `var boundNavPath: [AppNavigationDestination] = [.training]`, simulate `NavigationStack`'s pop write (`AppRootView.swift:48-57`) by setting **`boundNavPath = []`** (`#expect(boundNavPath.isEmpty)`) FIRST while a teardown is suspended in `.finishingSession` and subsequently fails, THEN call `await AppNavigationPathReducer.handlePathChange(boundNavPath, router: router) { boundNavPath = $0 }` → assert that the reducer's `reconcile` closure **actively restores `boundNavPath == [.training]`** (removing `reconcile` fails the test), `abortTrainingFromExternalPop()` returns `false`, `router.activeTraining != nil`, and `router.operationPhase == .activeSession` (plus source check pinning `AppRootView.handleNavPathChange` delegates to `AppNavigationPathReducer.handlePathChange` with `{ navPath = $0 }`); **`[R8 #4]` `cancelSessionTeardown(token:)` -> `.idle` and `continueTraining()` nil-resume -> `.idle` both trigger `startAnalyticsLoad()` when `isAnalyticsPresented == true`**, and `performLoadHome()` committed while `.idle` triggers `startAnalyticsLoad()`;
  - **`[R8 #4]` `selectAnalyticsRange` while an in-flight scoped `loadTradeOperations` task is running keeps that same-scope fetch alive**: **`startAnalyticsLoad()`** owns cancelling prior `analyticsLoadTask` and incrementing `analyticsLoadGeneration &+= 1` upon fetch start (while `dismissAnalytics()` and `deleteArchivedEpoch()` also cancel/increment on non-fetch invalidation); `selectAnalyticsRange(_:)` only updates `analyticsRange` and calls `rebuildAnalyticsSnapshot()` without touching `startAnalyticsLoad()`, `analyticsLoadTask`, or `analyticsLoadGeneration`;
  - `deleteArchivedEpoch` double-gen invalidation, `.idle` reload-failure fallback restart, missing-cache replay/review error staying on `.epoch(id)`, bankrupt `0` balance `.trade(.insufficientCash)`, anti-spoiler.
- Create `AppRouterSQLiteIntegrationTests.swift` running the Spec `L714` real-SQLite `DefaultAppDB` + `AppContainer` + `AppRouter` loop end-to-end (`seedDebugFixtures` → `loadHome()` → `resumePending()` → `finalize()` → reset → `openAnalytics` / `selectAnalyticsScope` / `.career` → `deleteArchivedEpoch`).
- Update `AppRouterTests.swift`: update `makeRouter` to use shared `InMemoryAppLedger` AND migrate legacy `exitTraining()`, `sessionEnded(recordId:)`, and `presentReplaySettlement(record:)` callers (`L238-335`) to tokenized/FSM APIs (`beginSessionTeardown` + `completeExitTraining(token:)` / `abortTrainingFromExternalPop()`, `sessionEnded(recordId:teardownToken:)`, `presentReplaySettlement(record:teardownToken:)`).
- **`[R8 #5]` Update `Render/FinalizeFailureAlertSourceGuardTests.swift` (`L130-150, 450-505`)**:
  - Keep `.alert("结算入账失败")` button count (`3`), failure-origin/re-presentation (`recoveryAlertsAreWired`), `cannotPreserveCopyDistinguishesReasons`, `alertCopyIsTruthful`, literal `discardFailedFrom = .settlementFailure` inside `"结算入账失败"` (`TrainingView.swift:227-244`), literal `discardFailedFrom = .saveProgressFailure` inside `"保存进度失败"` (`TrainingView.swift:318-330`), and `cannotPreserveCopy` (`TrainingView.swift:831-865`) + `Button("放弃本局", role: .destructive)` intact inside `TrainingView.swift` (keeping `originAndRestoreDirectionsArePinned` at `L130-150` green without rewriting literal assignments to a variable);
  - Update ALL 5 teardown slice assertions — `nonDestructiveExitExists`, `exitHandlesAllThreeOutcomes`, `discardExitsOnlyOnSuccess`, **`destructiveButtonIsMarked`**, `noSwallowedDiscardAnywhere` — so `TrainingView.swift` alert slice verifies intent hooks (and `.destructive` role + button target) while tracing named button helper calls from `TrainingView.swift` into `TrainingView+Teardown.swift` for `lifecycle.exitPreservingProgress()`, 3-outcome branch (`savedCurrentState`/`keptEarlierCheckpoint`/no-exit on `.cannotPreserve`/`.notApplicable`), `do { try await lifecycle.discard(); ... }`, `completeExit(token)`/`cancelTeardown(token)`, and zero `try? await lifecycle.discard()`.

- [ ] **Step 2: Run router & guard tests to verify failure**

Run: `swift test --package-path ios/Contracts --filter "AppRouterEpochsTests|AppRouterSQLiteIntegrationTests|AppRouterTests|FinalizeFailureAlertSourceGuardTests"`
Expected: FAIL — missing `OperationPhase`, `TrainingTeardownHooks`, `AppRouter+Epochs`, `AppRouterSQLiteIntegrationTests`.

- [ ] **Step 3: Implement `AppRouter` FSM, `TrainingView+Teardown.swift`, `AppRouter+Epochs/Analytics`, and `AppRootView` wiring**

- Implement Spec §5.1 (in `performLoadHome()`, when `loadLedgerSnapshot()` throws `.dbCorrupted` and `probeActiveEpoch()` returns `.valid(activeEpoch)`, run **single-transaction** non-pending recovery **`let snapshot = try repo.loadLedgerSnapshotIgnoringPending()`** — honoring `Spec:383` single read transaction atomicity — and construct `HomeContent` with `configuredCapital: snapshot.activeStatistics.currentCapital`, `options.initialCapital = snapshot.activeEpoch.initialCapital` — NOT `settings.settings.initialCapital` — `HomeSessionContext(hasPending: false, hasCachedSets: availableCount > 0, replaySlotRecordId: snapshot.auxiliary.replaySlotRecordId, reviewMarkers: snapshot.auxiliary.reviewMarkers)`, and `availableCacheCount: availableCount`, keeping Home/Analytics active-epoch parity alongside `"开始训练"` CTA and `startTraining()`), enforcing both **`[R8 #4]`** fixes:
  1. **Every** transition returning `operationPhase` to `.idle` (`completeExitTraining`, `sessionEnded` failure path, `confirmSettlement`, `abortTrainingFromExternalPop`, `cancelSessionTeardown` fallback when returning `.idle`, **`continueTraining()` nil-resume exit at `AppRouter.swift:142-149`**, and all `.mutatingEpoch` completions/errors) goes through **`transitionToIdleAndRefreshAnalyticsIfNeeded()`**, and `performLoadHome()` committed branch calls `if isAnalyticsPresented && operationPhase == .idle { startAnalyticsLoad() }`.
  2. **Explicit invalidation ownership clarity**: **`startAnalyticsLoad()`** is the sole fetch-start owner cancelling prior `analyticsLoadTask` and incrementing `analyticsLoadGeneration &+= 1` before spawning each fetch (`dismissAnalytics()` and `deleteArchivedEpoch()` also cancel/increment on non-fetch invalidation); **`selectAnalyticsRange(_ range:)`** (`AppRouter+Analytics.swift:23-26`) guards `operationPhase == .idle`, updates `analyticsRange = range`, and calls `rebuildAnalyticsSnapshot()` **only** (never calling `startAnalyticsLoad()`, cancelling `analyticsLoadTask`, or bumping `analyticsLoadGeneration`, so same-scope fetches survive range changes).
- Implement **`@discardableResult public func abortTrainingFromExternalPop() async -> Bool`** returning `true` only when session exited and `activeTraining == nil` (returning `false` when rejected during `.finishingSession` or restored to `.activeSession` on teardown failure), and add **`AppNavigationPathReducer.handlePathChange(_ newPath:, router:, reconcile:)`** in `HistoryDialogPresentation.swift` calling `reconcile(desiredPath(...))` whenever `!exited`; wire `AppRootView.handleNavPathChange(_ newPath:)` directly to `Task { await AppNavigationPathReducer.handlePathChange(newPath, router: router) { navPath = $0 } }`.
- Extract `TrainingView+Teardown.swift` (`< 150` LOC): define cross-platform `public struct TrainingTeardownHooks` (and `.noop`) outside `#if canImport(UIKit)`, wrap `extension TrainingView` inside `#if canImport(UIKit)`, widen only required stored properties in `TrainingView.swift` (`lifecycle`, `onExit`, `onSessionEnded`, `onReplaySettlement`, `teardownHooks`, plus needed `@State` teardown state) from `private` to `internal`, and keep the two **literal** assignments (`discardFailedFrom = .settlementFailure` at `L227-244` and `discardFailedFrom = .saveProgressFailure` at `L318-330`) plus `cannotPreserveCopy` (`L831-865`) in `TrainingView.swift` (calling throwing teardown helpers or passing explicit failure closures so `originAndRestoreDirectionsArePinned` remains intact). Update `AppRootView.swift` for all 3 Task 5 touchpoints (`.training` `teardownHooks`, `handleNavPathChange` calling `AppNavigationPathReducer.handlePathChange` with `{ navPath = $0 }`, and `.settlement` `.interactiveDismissDisabled(true)` + dismiss fallback; analytics/archive/recovery UI deferred to Task 6 so Task 5 compiles independently).

- [ ] **Step 4: Run router, teardown, alert guards, SQLite router integration, and Catalyst UIKit compile check**

Run:
```bash
swift test --package-path ios/Contracts --filter "AppRouterEpochsTests|AppRouterSQLiteIntegrationTests|AppRouterTests|FinalizeFailureAlertSourceGuardTests|CoordinatorDefaultStyleSourceGuardTests" && \
(cd ios/Contracts && xcodebuild build-for-testing -scheme KlineTrainerContracts-Package -destination 'platform=macOS,variant=Mac Catalyst' -derivedDataPath /tmp/derived-catalyst-check)
```
Expected: Host tests PASS (0 failures) and UIKit-gated `AppRootView`/`TrainingView+Teardown` build cleanly on Mac Catalyst.

- [ ] **Step 5: Commit Task 5**

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/App/ \
  ios/Contracts/Sources/KlineTrainerContracts/UI/HistoryDialogPresentation.swift \
  ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingView+Teardown.swift \
  ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingView.swift \
  ios/Contracts/Tests/KlineTrainerContractsTests/ \
  ios/Contracts/Tests/KlineTrainerPersistenceTests/AppRouterSQLiteIntegrationTests.swift
git commit -m "feat(router): add OperationPhase FSM, tokenized TrainingView teardown, and epoch/analytics sync"
```

---

### Task 6: Modular SwiftUI Views & Source Guard Suite

**Files:**
- Create: `ios/Contracts/Sources/KlineTrainerContracts/UI/{AnalyticsEpochBarView.swift,EpochArchiveSheetView.swift,AnalyticsEpochRecordsCardView.swift,SettingsPanel+Recovery.swift}`
- Create: `ios/Contracts/Tests/KlineTrainerContractsTests/TrackDEpochSourceGuardTests.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/App/AppRootView.swift` (wire `AnalyticsView(initialScope:)`, `EpochArchiveSheetView`, and `SettingsPanel` recovery panel)
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/{HomeAssetCardView.swift,HomeView.swift,AnalyticsView.swift,AnalyticsEquityCardView.swift,SettingsPanelContent.swift,SettingsPanel.swift,SettingsInitialCapitalView.swift}`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/UI/SettingsPanelContentTests.swift` (only if copy expectations need updating while keeping 0-textfield guarantee)

**Interfaces:**
- Consumes: `HomeContent`, `AnalyticsContent`, `EpochArchiveContent`, `AppRouter` epoch actions/presentations.
- Produces:
  - `HomePrimaryActions` 5-param init (adding defaulted `onOpenArchiveHistory: @escaping () -> Void = {}`)
  - `AnalyticsEpochPresentation` & `AnalyticsEpochActions` passed to defaulted `AnalyticsView.init`
  - Optional `epochCorruptionMessage`, `onRetryLedgerReload`, `onForceResetSettings` on `SettingsPanel` / `SettingsPanelActions`

- [ ] **Step 1: Write failing `TrackDEpochSourceGuardTests.swift` & UI smoke/compatibility assertions**

Verify in `TrackDEpochSourceGuardTests.swift`:
- New pure-logic files (`TrainingEpoch.swift`, `EpochRepository.swift`, `AnalyticsEpochModels.swift`, `AnalyticsCareerEngine.swift`, `EpochArchiveContent.swift`) strictly `import Foundation` only (zero `SwiftUI` / `UIKit`), zero `pending_training` / `pending_replay` references, zero `!` force unwraps.
- `HomeView` remains bare concrete type (`HomeViewSourceCompatTests` passes); all new files (including `TrainingView+Teardown.swift` & `TrainingSessionCoordinator+Epochs.swift`) AND all other modified files (`AnalyticsView`, `AnalyticsContent`, `HomeView`, `HomeAssetCardView`, `SettingsPanel`, `DefaultAppDB`, `AppState`, `TrainingSessionCoordinator`) remain `< 500` LOC (pre-existing `TrainingView.swift` 1,115 LOC and `InMemoryFakes.swift` 826 LOC explicitly exempted).

- [ ] **Step 2: Run guard & compat tests to verify failure**

Run: `swift test --package-path ios/Contracts --filter "TrackDEpochSourceGuardTests|HomeViewSourceCompatTests|SettingsPanelContentTests"`
Expected: FAIL — missing new UI files / source guard definitions.

- [ ] **Step 3: Implement modular SwiftUI views per Spec §5.2**

- Create `AnalyticsEpochBarView.swift`, `EpochArchiveSheetView.swift` (career row + active epoch + archived list with view/edit-30-120-char/delete confirmation alert), `AnalyticsEpochRecordsCardView.swift`, `SettingsPanel+Recovery.swift`.
- Update `AppRootView.swift` (wire `AnalyticsView`, `EpochArchiveSheetView`, and recovery panel), `HomeAssetCardView.swift`, `HomeView.swift`, `AnalyticsView.swift` (`AnalyticsEpochBarView` above empty branch, `hasAuthoritativeHero` Hero, `.career` Card 4 when `hasDiagnosticData`, `AnalyticsEpochRecordsCardView` on archived epochs even when chart empty), `AnalyticsEquityCardView.swift`, `SettingsPanelContent.swift`, `SettingsPanel.swift` (no input fields on reset alert), `SettingsInitialCapitalView.swift` (direct atomic reset without prompt + save-only copy clarity).

- [ ] **Step 4: Run UI guard, compatibility tests, and Catalyst UIKit compile check**

Run:
```bash
swift test --package-path ios/Contracts --filter "TrackDEpochSourceGuardTests|HomeViewSourceCompatTests|SettingsPanelContentTests" && \
(cd ios/Contracts && xcodebuild build-for-testing -scheme KlineTrainerContracts-Package -destination 'platform=macOS,variant=Mac Catalyst' -derivedDataPath /tmp/derived-catalyst-check)
```
Expected: PASS (0 failures) and UIKit/Catalyst views build cleanly.

- [ ] **Step 5: Commit Task 6**

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/App/AppRootView.swift \
  ios/Contracts/Sources/KlineTrainerContracts/UI/ \
  ios/Contracts/Tests/KlineTrainerContractsTests/TrackDEpochSourceGuardTests.swift \
  ios/Contracts/Tests/KlineTrainerContractsTests/UI/SettingsPanelContentTests.swift
git commit -m "feat(ui): add epoch bar, archive manager sheet, recovery panel, and source guards"
```

---

### Task 7: Full Cross-Language, Mac Catalyst, iOS Simulator & Quality Gate Verification

**Files (baseline sync only if Catalyst test count crosses `±30` threshold):**
- Inspect/conditionally update: `.github/scripts/catalyst-total-baseline.txt`, `.github/scripts/catalyst-gate.test.sh`, `FinalizeFailureAlertSourceGuardTests.swift` (decouple historical doc check from live baseline ONLY if baseline changes; NEVER edit `docs/superpowers/acceptance/2026-09-01-finalize-alert-truthful-exit.md`)

- [ ] **Step 1: Run full host `swift test`, backend `pytest`, schema drift, and M0.4 Gate 2 scripts**

Run:
```bash
swift test --package-path ios/Contracts && \
pytest backend/tests/test_frozen_contract_texts.py backend/tests/test_qmt_pilot_db.py backend/tests/test_publish_bundle.py && \
bash scripts/check_app_schema_drift.sh && \
bash scripts/check_p4_apperror_gate.sh && \
bash tests/scripts/test-check-p4-apperror-gate.sh
```
Expected: All exit `0` with zero skipped assertions.

- [ ] **Step 2: Run Mac Catalyst `xcodebuild test` + Catalyst gate scripts**

Follow `.github/workflows/catalyst-build.yml:50-82` exact sequence with clean bundle path & fail-fast chaining:
```bash
rm -rf /tmp/catalyst.xcresult && \
bash .github/scripts/catalyst-gate.test.sh && \
(cd ios/Contracts && set -o pipefail && xcodebuild test -scheme KlineTrainerContracts-Package -destination 'platform=macOS,variant=Mac Catalyst' -only-testing:KlineTrainerContractsTests -derivedDataPath /tmp/derived -resultBundlePath /tmp/catalyst.xcresult 2>&1 | tee /tmp/catalyst-build.log) && \
bash .github/scripts/catalyst-gate.sh /tmp/catalyst-build.log
```
If new tests exceed the `±30` baseline tolerance, update `.github/scripts/catalyst-total-baseline.txt`, decouple live baseline vs historical doc inside `FinalizeFailureAlertSourceGuardTests`, keep `.github/scripts/catalyst-gate.test.sh` offline fixtures consistent, and re-run both Catalyst commands to green.

- [ ] **Step 3: Run iOS Simulator build and SwiftLint/Lizard quality check**

Run:
```bash
xcodebuild build -project ios/KlineTrainer/KlineTrainer.xcodeproj -scheme KlineTrainer \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath /tmp/app-derived CODE_SIGNING_ALLOWED=NO && \
./scripts/quality-check.sh --swift --incremental --base origin/main --enforce-mode lint
```
Expected: iOS Simulator build and `--swift --incremental` pass with exit `0` and zero new SwiftLint or Lizard debt across all modified/added files (if running full `--swift`, document any untouched pre-existing baseline exemptions separately).

- [ ] **Step 4: Commit any Task 7 baseline sync (if modified)**

Commit `.github/scripts/` / decoupled guard test cleanly if touched, verify `git status` shows zero stray/temp files, then prepare for independent **L3 Pre-PR Review**.

---

## Self-Review Check (Before L3 Plan Review)
- Spec `§1–§6`, Spec carry-forward fixes (`R8 #3`–`#5`), L3 Plan Review R1–R4, AND all L3 Plan Review R5 fixes (6 Majors: complete `TrainingEpoch*` + stamped `PendingTraining`/`TrainingRecord` `Codable` round-trip cutover in Task 2, atomic single-transaction `loadLedgerSnapshotIgnoringPending()` recovery + Home/Analytics active `.all` parity assertions, `PersistenceIntegrationFixtures.swift` & `SessionFinalizationCapitalTests` migration, `download_acceptance_journal` + distinct grandparent-file vs parent-file `DefaultAppDB.init` fixtures, Swift 6 checked `Sendable` immutable `onLedgerSnapshotAfterFirstQuery` + SQLite `busyCallback` confirmed concurrent overlap proof, and `boundNavPath = []` before `AppNavigationPathReducer.handlePathChange` restoration test) are completely covered in Tasks 1–7.
- All symbols, test names, signatures, thresholds (`1e-6`, `1e12`, `30`/`120`, `user_version = 9`, `"1.18"`), and gate commands match the live repository and spec verbatim with zero placeholders.

---

## Plan Review Record

- **Review Tier**: Independent L3 Plan Review (`Review Routing V1.7.1`, `openai-codex/gpt-6.2-sol`, `--thinking high`, read-only tools `read,grep,glob`)
- **Rounds**: `6 / 6 / 6` (Rounds 1–3 baseline; Budget Extensions Round 4, Round 5, and Round 6; escalation to Astra declined due to zero disagreement or stagnation)
- **Verdict**: `BLOCKED` (**0 Critical** / **4 localized Majors** / **1 Minor**)
- **Spec Disposition**: Option A carry-forwards `R8 #3`, `R8 #4`, and `R8 #5` integrated in Plan and enforced in Tasks 3, 5, and 7.
- **Plan Disposition**: **User approved Option A + A1 (`executing-plans` inline TDD execution)** — the 5 remaining items from Round 6 are mandatory implementation-time carry-forwards verified by TDD and final **L3 Pre-PR Review**:
  1. `[R6 #1]` `DefaultAppDB`: declare `internal let onLedgerSnapshotAfterFirstQuery: (@Sendable () -> Void)?` (immutable stored property, cross-file accessible by `DefaultAppDB+EpochRepository.swift`).
  2. `[R6 #2]` `EpochLedgerIntegrationTests`: use an unhooked `DefaultAppDB(dbPath:)` (or one-shot hook) for the post-delete snapshot verification + bounded 5s semaphore timeouts so `test_realSQLite_concurrentSnapshotReadAndArchiveDeleteIsolation` can never hang.
  3. `[R6 #3]` `AppRouterEpochsTests` / `AppRouterSQLiteIntegrationTests`: use `.activeEpoch` (not `.active`), `"10 万"` (`HomeContent.swift:290-301`), and match authoritative active `.all` Hero currency formatting cleanly without breaking legacy `AnalyticsContentTests.swift:77` (`"¥ 5,000"`).
  4. `[R6 #4]` `AppContainer.swift:18-31` & `AppContainer+DebugSeed.swift:55-58`: translate directory creation / `seedDebugFixtures` boundary errors via `PersistenceErrorMapping.translate(error)` and include both files in M0.4 Gate 1 & Gate 2.
  5. `[R6 Minor #1]` Task 3 focused verification command includes `SessionFinalizationCapitalTests` alongside `SessionFinalizationPortTests`.
