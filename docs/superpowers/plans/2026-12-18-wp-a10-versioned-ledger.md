# WP-A10-VersionedLedger Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Deliver an isolated, versioned exact-cash settlement ledger (`writerVersion = 1`, persisted `closingCash`, `epochRevision`, `settlementRequestDigest`) for `.m1` (`trainingSetSchemaVersion == 3`), backed by a shared pure-value `LedgerKernel`, atomic `app.sqlite` `0014` persistence, raw 5-class SQLite slot CAS, `#303` corrupt `.m1` dual-slot preservation/same-SHA repair, `replaySessionKey` instance isolation, and backward-compatible B3/B4 backend parity without breaking `.v2Legacy` (`.m3`) or pre-0014 `.m1` history.

**Architecture:** Extract all ledger math, frozen fee verification, pre-mutation trade checks, and deterministic atomic-tick MTM/drawdown scheduling from `startTick` into a single I/O-free pure-value `LedgerKernel` in `KlineTrainerContracts`, parameterized by `LedgerSemanticMode` (`.v2Legacy`, `.m1HistoricalRead`, `.v3Versioned`). Persist `closing_cash`, `writer_version`, `epoch_revision`, and `settlement_request_digest` (hashed over raw pre-`draw_uuid`-remint inputs) via additive GRDB migration `0014_v1.26_versioned_ledger` (`user_version = 12`), bind raw multi-column pending slots + sidecars with 5-storage-class `PendingSlotCASToken`, preserve dual `.m1` slots across `#303` cache corruption with narrow same-SHA repair, enforce 4-outcome receipt reconciliation in `TrainingSessionCoordinator` + `SessionFinalizationPort`, and extend B3/B4 Python Pydantic models with selective `None` omission and strict type validation while keeping PostgreSQL `0011_sync_state_stream` unchanged.

**Tech Stack:** Swift 6.0 (`KlineTrainerContracts`, `KlineTrainerPersistence`, `KlineTrainer`), `CryptoKit` (`SHA256`), `GRDB.swift` `6.29.3`, Swift Testing + XCTest, Python 3.11 + Pydantic v2 + FastAPI + `pytest`, OpenAPI `3.0.3`.

**Spec:** [docs/superpowers/specs/2026-12-18-wp-a10-versioned-ledger-design.md](../specs/2026-12-18-wp-a10-versioned-ledger-design.md)

**Workflow & Gate Order:** `Spec PASS` (`f752a312f31d487fd7bc78f6f1b34a2dc8ac9172`) -> **Independent L3 Plan Review PASS (mandatory BEFORE starting Tasks 1–7)** -> Serial Test-First Implementation & Scoped Verification (Tasks 1–6) -> Full Local Gates + Native iOS Simulator Synthetic Runtime + **Independent Visual Review PASS** (Task 7) -> **Full-Branch Independent L3 Pre-PR Review PASS BEFORE PR creation** -> Open PR -> Actual Remote GitHub CI (`Ubuntu Backend 0 skipped / 0 failed / 0 errored`, `Mac Catalyst`, `iOS App Build`) -> Project CODEOWNERS Approval (`@agateuu1234-bit`).

**Execution & Failure Handling:** Ordinary repairable compile/test failures encountered during Red->Green cycles or verification gates are fixed strictly within the active task scope and re-run cleanly (preserving real failure/fix evidence). Only stop and escalate on true material blockers (exact source contradicting approved spec, `app_schema_v1.sql` baseline conflict, cross-WP scope expansion, or persistent unresolvable environment blockage).

---

## Global Constraints

- **Scope & Hard Red Lines**:
  - Deliver only `WP-A10-VersionedLedger` (Route II / `W3 / L3`). Do NOT implement conditional orders / TP-SL (`WP-A10`), call auction (`WP-A11`), auth UI (`WP-A12`), or sync engine (`WP-A13`).
  - Zero added cash expenditure (`$0.00`); zero external production deploy; zero new third-party dependencies; `ios/**` develops strictly serially on branch `feat/wp-a10-versioned-ledger` from `origin/main` `9c49be08c2ef0b5750ba2c2a9cb79f15588d98e1`.
  - Do NOT modify frozen `ios/sql/app_schema_v1.sql`, `AppDBMigrations.v1_4_baselineDDL`, PostgreSQL `0011_sync_state_stream` (`backend/sql/schema.sql`), training-set SQLite (`PRAGMA user_version = 3`), `P2 journal states` (`v2`), or `.github/CODEOWNERS` / `.claude/` governance files.
- **Version Matrix (`M0.1` / `M0.3` / OpenAPI)**:
  - `CONTRACT_VERSION`: `"1.25"` -> `"1.26"` (`Models.swift`, `backend/qmt_pilot_db.py`, `docs/governance/m01-schema-versioning-contract.md`, `kline_trainer_modules_v1.4.md`).
  - `app.sqlite` GRDB migration: `0013_v1.25_immutable_cache_manifest` (`user_version = 11`) -> `0014_v1.26_versioned_ledger` (`user_version = 12`).
  - Swift models (`M0.3`): `1.6` -> `1.7`; OpenAPI / FastAPI: `"1.9"` -> `"1.10"`.
  - `backend/DEPLOY_CLOUD.md` & `docs/runbooks/2026-08-24-qmt-nas-deployment.md`: append `"1.26"` / `"1.10"` compatibility note (`PG 0011 / P6b 332` unchanged) so `test_prod_ops_hardening.py` passes without altering NAS/Cloud ops commands.
  - Preserve `supportedSchemaVersions: SUPPORTED_TRAINING_SET_SCHEMA_VERSIONS` in `TrainingSessionCoordinator.swift` and `CacheManagementService`, and `openAndVerifyForLease(sqliteURL:meta:)` in `DownloadAcceptanceRunner.swift` (`test_frozen_contract_texts.py`).
- **Numeric, Persistence & Security Rules**:
  - No money cap, no multiplicative scale tolerance, and no `closing_cash` backfill on legacy records (`writerVersion == nil`).
  - `Sources/` must compile with **zero compiler warnings** across Host, Mac Catalyst, and iOS Simulator builds.
  - No local private filesystem paths, billing IDs, or user data in any tracked file; use repository-relative links only.
  - Keep existing `writerVersion == nil` (`.v2Legacy` `.m3` and historical `.m1` read/continuity) intact; do NOT forge `writerVersion = 1` on debug/import/reset paths or v2 fixtures.

---

## Review Focus

The five high-risk edge cases implied by the spec that could silently break production if untested are pinned directly to their owning tasks:

1. **Pre-0014 v3 `pending_training` skipping intermediate `2e20` mark under coarse-step (`maxDrawdown == 0.0` in old domain) vs truly invalid drawdown (`peakCapital = 0.5, maxDrawdown = 1e308`)** -> **Task 5** (Path A validates old domain & replays v1 `DrawdownAccumulator` across atomic ticks `startTick...globalTickIndex` before atomic DB upgrade; Path C preserves raw slot fail-closed on invalid drawdown).
2. **Dual slots (`pending_training` + `pending_replay` + sidecars) referencing the same corrupt/0-byte/missing `.m1` file vs `.healthyWrongDigest` vs `activeReaderCounts[sha] > 0`** -> **Task 4** (resuming one slot never clears the other slot/sidecar; `is_installed = 0, has_local_owner = 0` keeps `bound` + `bound_sha256`; active reader blocks eviction/repair; `.healthyWrongDigest` never overwrites; only verified same-SHA staging file repairs).
3. **Unknown-outcome / post-commit `finalize` retry after `draw_uuid` remint, subsequent settlements, or epoch switch vs same-key payload tampering** -> **Task 3 & Task 5** (`SettlementRequestFingerprint` hashed over raw inputs before `draw_uuid` remint; matched receipt returns `(existing.id, authoritativeActiveCapital)` without overwriting `total_capital` or reopening edits; mismatched receipt stays `finalizeFailed` with `terminating = true` and `frozenSettlementRequest`, never converging to `handleSessionEnded`).
4. **Same-second Replay collision (`(recordId, startedAt)` identical) and `Raw CAS` column type confusion (`BLOB` injected into `TEXT` column)** -> **Task 3 & Task 4** (`replaySessionKey` isolates `ReplayEnvelope` sidecar, `CachePendingSlotOwner`, and `clearReplay(ifReplaySessionKey:)`; `RawSQLiteRowEncoder` tags all 5 SQLite storage classes verbatim without `JSONDecoder`).
5. **Non-finite / overflow MTM equity (`1e308` holding value) and `abs(rate) * 100` overflow in UI vs `ops == []` zero-op terminal settlement without prior checkpoint** -> **Task 2 & Task 5** (`EquityValuation.unavailable` skips `DrawdownAccumulator.update` and displays `"—"` without `.dbCorrupted` or `"inf%"`/`"0.00%"`; `ops == []` with no prior pending row validates `startTick <= terminalTick <= maxTick` and finalizes atomically).

---

## File Structure & Dependency Map

| Task | Scope & Handoff Boundary | Primary Files Created / Modified |
|---|---|---|
| **Task 1** | M0.1 `1.26` / M0.3 `1.7` models, `0014` migration, `SettlementRequestFingerprint`, existing version guard sync | `Models.swift`, `AppState.swift`, `TrainingEpoch.swift`, `PendingReplayRepository.swift`, `PendingTrainingRepository.swift`, `SettlementRequestFingerprint.swift`(new), `AppDBMigrations.swift`, `AppDBMigrations+0014.swift`(new), `m01-schema-versioning-contract.md`, `kline_trainer_modules_v1.4.md`, 18 Swift version tests + 3 new tests |
| **Task 2** | Shared pure-value `LedgerKernel` (C1–C7, `startTick` lower bound, atomic-tick schedule, K-line-free settlement replay verifier), `TradeCalculator` / `PositionManager` / `TrainingEngine` / `ReviewLedger` convergence | `LedgerKernel.swift`(new), `TradeCalculator.swift`, `PositionManager.swift`, `TrainingEngine.swift`, `ReviewLedger.swift`, `PendingSlotCleaner.swift`, 3 new test suites |
| **Task 3** | `DefaultAppDB` `0014` read/write, commit-order `id` folding, `SettlementRequestFingerprint` before `draw_uuid` remint, static `SessionFinalizationPort: SessionReceiptReconciliationPort` + `LedgerKernel` lock-safe count/cash gate, raw `RecordRepository.loadRecordBundleRawFees(id:)` preserving legacy `loadRecordBundle`/`listRecords` sanitization, 5-class `Raw CAS` + `upgradePre0014V3ReplayAtomically`, `replaySessionKey` repo/sidecar, all conformers | `RecordRepository.swift`, `SessionFinalizationPort.swift`, `AcceptanceJournalDAO.swift` (`AppDB`), `PendingSlotCASToken.swift`(new), `RawSQLiteRowEncoder.swift`(new), `RecordRepositoryImpl.swift`, `EpochRepositoryImpl.swift`, `PendingTrainingRepositoryImpl.swift`, `PendingReplayRepositoryImpl.swift`, `PendingPeriodStateSidecar.swift`, `DefaultAppDB*.swift`, `AppContainer+DebugSeed.swift`, `InMemoryAppLedger.swift`, `InMemoryFakes.swift`, `TrainingSessionPersistenceTests.swift`, `AppRouterEpochsTests.swift`, `AppRouterAnalyticsTests.swift`, `InMemoryDBFakesTests.swift`, `TrainingSessionCoordinatorTests.swift`, 4 new test suites |
| **Task 4** | `#303` corrupt `.m1` dual-slot preservation, narrow same-SHA repair, `activeReaderCounts` guard, `replaySessionKey` lease verification | `CacheManifestDAO.swift`, `CacheManifestDAOImpl.swift`, `CacheManifestDAOImpl+Lifecycle.swift`, `DefaultAppDB+CacheManifest.swift`, `DefaultFileSystemCacheManager+Lease.swift`, `DefaultFileSystemCacheManager+Publish.swift`, `PendingSlotCleaner.swift`, `InMemoryFakes.swift`, 1 new concurrency/repair suite |
| **Task 5** | `TrainingSessionCoordinator` lifecycle (`autosaveGeneration`, external `fenceAndDrainAutosaves()`, `frozenSettlementRequest` 4-outcome check, 3-phase save verify, §4.2 3-way pre-0014 v3 convergence), synthetic `#if DEBUG` simulator scenarios, UI truthfulness & blind privacy | `TrainingSessionCoordinator*.swift`, `AppRouter.swift`, `AppRouter+Epochs.swift`, `AppRootView.swift`, `HomeView.swift`, `HomeContent.swift`, `HomeSparkline.swift`, `AnalyticsCareerEngine.swift`, `AnalyticsFormatting.swift`, `EpochArchiveContent.swift`, `SettlementContent.swift`, `TrainingTopBarContent.swift`, `HistoryActionContent.swift`, `HistoryActionSheet.swift`, `TrainingView.swift`, `TrainingView+Teardown.swift`, `DebugFixtureData.swift` + `AppContainer+DebugSeed.swift` (`#if DEBUG` synthetic scenario hook), 4 new test suites + UI formatter test alignment |
| **Task 6** | Backend B3/B4 selective `None` serialization, strict validation, `verify_record_and_fold` v1 parity, OpenAPI `1.10`, frozen contract & ops doc sync | `backend/qmt_pilot_db.py`, `backend/app/main.py`, `backend/app/sync_settled_models.py`, `backend/app/sync_settled_repo.py`, `backend/app/sync_state_models.py`, `backend/app/sync_state_retypers.py`, `backend/openapi.yaml`, `backend/DEPLOY_CLOUD.md`, `docs/runbooks/2026-08-24-qmt-nas-deployment.md`, `backend/tests/*` |
| **Task 7** | Full Host/XcodeHost, native TSan, Mac Catalyst strict gate (`3158` / `292` baseline sync), Generic iOS App build, synthetic Simulator + Visual Gate, Backend local & post-PR Ubuntu CI, incremental quality check | `.github/scripts/catalyst-total-baseline.txt`, `.github/scripts/catalyst-uikit-baseline.txt`, `docs/superpowers/acceptance/2026-09-01-finalize-alert-truthful-exit.md`, `.github/scripts/fixtures/pass-main-current.log` & `all-passed.tests.json`, `.github/scripts/catalyst-gate.test.sh` (only when verified Catalyst counts/UIKit tests change), `PROJECT_STATUS.md` |

> **Test Runner & Pinned Native Packages Note:**
> - **Pinned Checkout Evidence (`ios/Contracts/Package.resolved`, `version: 3`, `originHash: cac5ef250cf1fe037e5a852e0812f001e0d75b2e2c03ca27862429d59628ba3a`)**: `grdb.swift` (`version: 6.29.3`, revision `2cf6c756e1e5ef6901ebae16576a7e4e4b834622`) and `zipfoundation` (`version: 0.9.20`, revision `22787ffb59de99e5dc1fbfe80b19c97a904ad48d`).
> - **No Sandbox Bypass**: Never pass `--disable-sandbox` to `swift test` or `xcodebuild`. Prefer `swift test --package-path ios/Contracts` when host SwiftPM succeeds.
> - **Native `xcodebuild` Fallback (Pinned Packages + Distinct Derived/Result Paths)**: When nested SwiftPM sandboxing blocks `swift test`, set `PINNED_PACKAGES` to an existing verified local `SourcePackages` directory or a uniquely prepared offline `SourcePackages` checkout matching `Package.resolved` (without hardcoding private paths in tracked files) and pass `-clonedSourcePackagesDirPath "$PINNED_PACKAGES" -disableAutomaticPackageResolution -skipPackageUpdates` across Host, TSan, Catalyst, and iOS Simulator App runs, with distinct `RUN_ID`-scoped `-derivedDataPath` and `-resultBundlePath`:
>   - **Targeted Red/Green Host**: `(cd ios/Contracts && set -o pipefail && xcodebuild test -scheme KlineTrainerContracts-Package -destination 'platform=macOS' -only-testing:<TestTarget>/<SuiteName> -clonedSourcePackagesDirPath "$PINNED_PACKAGES" -disableAutomaticPackageResolution -skipPackageUpdates -derivedDataPath "/tmp/host-derived-$RUN_ID" -resultBundlePath "/tmp/host-$RUN_ID.xcresult")`
>   - **Full Host**: same command with `-only-testing:KlineTrainerContractsTests -only-testing:KlineTrainerPersistenceTests`
>   - **Native TSan (`platform=macOS`)**: `(cd ios/Contracts && set -o pipefail && xcodebuild test -scheme KlineTrainerContracts-Package -destination 'platform=macOS' -enableThreadSanitizer YES -only-testing:<TestTarget>/<SuiteName> -clonedSourcePackagesDirPath "$PINNED_PACKAGES" -disableAutomaticPackageResolution -skipPackageUpdates -derivedDataPath "/tmp/tsan-derived-$RUN_ID" -resultBundlePath "/tmp/tsan-$RUN_ID.xcresult")`
>   - **Catalyst & iOS Simulator App**: use distinct `CAT_DERIVED`/`CAT_XCRESULT` and `APP_DERIVED`/`APP_XCRESULT` paths with the same pinned-package flags (detailed in Task 7).

---

## Spec §6.1 Requirements & Verification Traceability Matrix

| §6.1 / Spec Requirement | Owning Task(s) | Verifying Tests & Gates |
|---|---|---|
| C1 (`1e20 -> 99.95 / 19990.0` + legacy `1e20` -> v1 `99.95` archive/B3 fold) | Task 2, Task 3, Task 5, Task 6 | `LedgerKernelTests`, `ClockRollbackLedgerOrderTests`, `Backend test_sync_settled.py` |
| C2 (`100 @ 0.01` rem `2` atomic reject, rem `10 -> 5.9995`, unable-to-force-close card) | Task 2, Task 5, Task 6 | `LedgerKernelTests`, `TrainingEngineVersionedLedgerTests`, `SettlementAndUITruthfulnessTests`, `test_sync_settled.py` |
| C3 (`100000.nextDown` / `5e-7` exact opening equality) | Task 1, Task 2, Task 3, Task 6 | `TrainingRecordClosingCashTests`, `LedgerKernelTests`, `SessionFinalizationVersionedTests`, `test_sync_settled.py` |
| C4 (`2^40 -> 7*2^35 + 2^-14`, `¥64`, no money cap / scale tolerance) | Task 2, Task 3, Task 6 | `LedgerKernelTests`, `SessionFinalizationVersionedTests`, `test_sync_settled.py` |
| C5 (Penultimate flat + `1e305/1e306` terminal bar, pre-mutation check, `0` ops valid even with no prior pending row) | Task 2, Task 3, Task 5, Task 6 | `TrainingEngineVersionedLedgerTests`, `SessionFinalizationVersionedTests`, `CoordinatorVersionedLifecycleTests`, `test_sync_settled.py` |
| C6 (`1500 @ greatestFiniteMagnitude` reject, `1e308` MTM `.unavailable` -> `"—"`, `DrawdownAccumulator` skip, `tierForFraction` no trap, multi-step == single-step drawdown, same-tick op order, `peak=0.5/maxDrawdown=1e308` reject, non-finite `returnRate` & UI `"—"`) | Task 2, Task 5 | `LedgerKernelTests`, `TrainingEngineVersionedLedgerTests`, `ReviewLedgerV3Tests`, `SettlementAndUITruthfulnessTests` |
| C7, `startTick` lower bound & exact `buyCount`/`sellCount` parity (Review validates all ops before step, no pre-filter, frozen `FeeSnapshot` + `TradeCalculator` constants, `0 <= startTick <= cutoffTick <= maxTick` incl. `ops == []`, `(globalTick, arrayIndex)` sort, no `sanitizedForLegacyCorruption()` in `.v3Versioned`, `buyCount`/`sellCount` exact match across Kernel/DB/B3) | Task 2, Task 3, Task 5, Task 6 | `LedgerKernelTests`, `SessionFinalizationVersionedTests`, `ReviewLedgerV3Tests`, `CoordinatorVersionedLifecycleTests`, `Backend test_sync_settled.py` |
| Migration `0014_v1.26_versioned_ledger` (`user_version = 12`), zero backfill, triggers on `training_records` / `pending_training` / `pending_replay`, `app_schema_v1.sql` frozen | Task 1 | `Migration0014Tests`, `UserVersionAssertionGuardTests`, `scripts/check_app_schema_drift.sh` |
| `SettlementRequestFingerprint` (raw LE binary + `normalizedZero.bitPattern` before `draw_uuid` remint), `epoch_revision` persisted | Task 1, Task 3 | `SettlementRequestFingerprintTests`, `SessionFinalizationVersionedTests` |
| 4-outcome static `SessionFinalizationPort: SessionReceiptReconciliationPort` check (matched/absent/mismatched/readFailure without write on absent or digest leak; all conformers wired) & `frozenSettlementRequest` mutation invalidation | Task 3, Task 5 | `SessionFinalizationVersionedTests`, `CoordinatorVersionedLifecycleTests`, `TrainingSessionPersistenceTests` |
| Commit-order `id` causal folding (`EpochRepositoryImpl.statistics`, `RecordRepositoryImpl.statistics`, `HomeSparkline`, `AnalyticsCareerEngine`, `EpochArchiveContent`) vs UI `(createdAt DESC, id DESC)` | Task 3, Task 5 | `ClockRollbackLedgerOrderTests`, `SettlementAndUITruthfulnessTests` |
| Pre-0014 v3 `pending_training` & `pending_replay` 3-way convergence (A: CAS-guarded atomic upgrade incl. skipped `2e20` mark / `newReplaySessionKey`; B: offline B3-mirror + zero cash-loss gate; C: fail-closed `unresumable` + `Raw CAS`) | Task 3, Task 5 | `CoordinatorPre0014UpgradeTests`, `HomeCorruptPendingRecoveryTests` |
| Raw 5 SQLite storage classes + sidecar `Raw CAS` (`BLOB` in `TEXT` column) | Task 3 | `RawPendingCASTests` |
| `#303` corrupt `.m1` dual-slot preservation, `.healthyWrongDigest` refusal, `activeReaderCounts` block, same-SHA repair, `.v2` unchanged | Task 4 | `CacheCorruptM1PreservationAndRepairTests` (+ TSan) |
| Fresh `.m1` & Replay source/pending verification (`loadRecordBundleRawFees` + un-sanitized `schemaVersion == 3` `loadPending`/`loadReplay`: valid raw `.m1` `nil` or `1` -> `.v3Versioned` + new `replaySessionKey`/`writerVersion=1`; historical dirty `nil` `.m1` -> sanctioned sanitized SOURCE effective fee ONLY + `.m1HistoricalRead`/`writerVersion=nil`; Replay resume requires raw pending fee finite/non-negative & exact full `FeeSnapshot` equality to source effective fee, builds resumed engine with verified source effective fee, routes dirty/mismatched pending to Path C unchanged; strict `v1` invalid rejected; `.m3` retains legacy sanitation), `replaySessionKey` isolation | Task 1, Task 3, Task 4, Task 5 | `PendingReplayKeyIsolationTests`, `RawPendingCASTests`, `CacheCorruptM1PreservationAndRepairTests`, `CoordinatorVersionedLifecycleTests`, `CoordinatorPre0014UpgradeTests` |
| Autosave `fenceAndDrainAutosaves()` boundary-only, `autosaveGeneration`, 3-phase save verify (no false saved), UI truthful recovery & blind privacy | Task 5 | `CoordinatorVersionedLifecycleTests`, `HomeCorruptPendingRecoveryTests`, `SettlementAndUITruthfulnessTests`, Simulator + Visual Gate |
| Backend B3/B4 selective `None` omission (`null` preserved otherwise), `StrictInt`/`StrictStr`, zero fixture digest drift, OpenAPI `1.10`, `M0.1` `1.26`, `PG 0011` unchanged | Task 6 | `backend pytest` (`test_sync_settled.py`, `test_sync_state_models.py`, `test_sync_state_routes.py`, `test_openapi.py`, `test_frozen_contract_texts.py`, `test_prod_ops_hardening.py` + Ubuntu strict CI) |
| Host/XcodeHost, TSan, Catalyst strict gate, Generic iOS App build, Quality/Lint | Task 7 | All Gate Commands in Task 7 |

---

### Task 1: M0.1 `1.26` / M0.3 `1.7` Models, `0014` Migration & `SettlementRequestFingerprint`

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Models/Models.swift:7`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Models/TrainingEpoch.swift:94-102`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/AppState.swift:19-123,157-329,335-493`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Persistence/PendingReplayRepository.swift:5-24`
- Create: `ios/Contracts/Sources/KlineTrainerContracts/Persistence/SettlementRequestFingerprint.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerPersistence/Internal/AppDBMigrations.swift:304-311`
- Create: `ios/Contracts/Sources/KlineTrainerPersistence/Internal/AppDBMigrations+0014.swift`
- Modify: `docs/governance/m01-schema-versioning-contract.md:27-35,96+`
- Modify: `kline_trainer_modules_v1.4.md:142-150,2239`
- Modify (existing Swift version assertions `user_version == 12` / `CONTRACT_VERSION == "1.26"`):
  - `ios/Contracts/Tests/KlineTrainerPersistenceTests/UserVersionAssertionGuardTests.swift`
  - `ios/Contracts/Tests/KlineTrainerPersistenceTests/M01MatrixSyncGuardTests.swift`
  - `ios/Contracts/Tests/KlineTrainerPersistenceTests/ReviewArchiveMigrationTests.swift`
  - `ios/Contracts/Tests/KlineTrainerPersistenceTests/Migration0009Tests.swift`
  - `ios/Contracts/Tests/KlineTrainerPersistenceTests/Migration0010Tests.swift`
  - `ios/Contracts/Tests/KlineTrainerPersistenceTests/Migration0012Tests.swift`
  - `ios/Contracts/Tests/KlineTrainerPersistenceTests/Migration0013Tests.swift`
  - `ios/Contracts/Tests/KlineTrainerPersistenceTests/TrainingResetPortTests.swift`
  - `ios/Contracts/Tests/KlineTrainerPersistenceTests/AppDB0005MigrationTests.swift`
  - `ios/Contracts/Tests/KlineTrainerPersistenceTests/AppDB0011EpochMigrationTests.swift`
  - `ios/Contracts/Tests/KlineTrainerPersistenceTests/AppDBMigrationsTests.swift`
  - `ios/Contracts/Tests/KlineTrainerPersistenceTests/PendingReplayPersistenceTests.swift`
  - `ios/Contracts/Tests/KlineTrainerPersistenceTests/CacheManifestDAOTests.swift`
  - `ios/Contracts/Tests/KlineTrainerPersistenceTests/PolylinePersistenceRoundtripTests.swift`
  - `ios/Contracts/Tests/KlineTrainerPersistenceTests/GoldenWavePersistenceRoundtripTests.swift`
  - `ios/Contracts/Tests/KlineTrainerContractsTests/ModelsTests.swift`
  - `ios/Contracts/Tests/KlineTrainerContractsTests/Render/RenderStateBuilderTests.swift`
  - `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/CycleFibTimeRulerIntegrationTests.swift`
- Test:
  - Create: `ios/Contracts/Tests/KlineTrainerPersistenceTests/Migration0014Tests.swift`
  - Create: `ios/Contracts/Tests/KlineTrainerContractsTests/SettlementRequestFingerprintTests.swift`
  - Create: `ios/Contracts/Tests/KlineTrainerContractsTests/TrainingRecordClosingCashTests.swift`

**Interfaces:**
- Produces:
  - `public let CONTRACT_VERSION = "1.26"`
  - `public enum LedgerWriterVersion { public static let v1ExactCash: Int = 1 }`
  - `LedgerNumericBounds.normalizedZero(_ value: Double) -> Double`
  - `LedgerNumericBounds.exactOpeningCapitalMatches(_ candidate: Double, expected: Double) -> Bool` (`normalizedZero(a) == normalizedZero(b)`, finite `> 0`)
  - `TrainingRecord`: optional `closingCash: Double? = nil`, `writerVersion: Int? = nil` (both at end of `CodingKeys`), plus `public func resolvedClosingCash() throws -> Double`
  - `PendingTraining`: optional `writerVersion: Int? = nil` (at end of `CodingKeys`)
  - `PendingReplay`: optional `writerVersion: Int? = nil`, `replaySessionKey: String? = nil` (at end of `CodingKeys`)
  - `ReplaySlotInfo`: `writerVersion: Int? = nil`, `startedAt: Int64 = 0`, `replaySessionKey: String? = nil`
  - `public enum SettlementRequestFingerprint`: `public static func digest(record: TrainingRecord, ops: [TradeOperation], drawings: [DrawingObject], sessionKey: String?) throws -> String` (64-char lowercase hex SHA-256 over tagged LE binary frame)
  - `AppDBMigrations`: `0014_v1.26_versioned_ledger` (`PRAGMA user_version = 12`)

**Staged Checkpoint & Failure Exit:** After Step 4, all Contracts + Persistence Swift tests (including `Migration0014Tests`, `UserVersionAssertionGuardTests`, `M01MatrixSyncGuardTests`) and `scripts/check_app_schema_drift.sh` must be green on `feat/wp-a10-versioned-ledger`. Note: Python `test_frozen_contract_texts.py` remains red on `"1.25"` -> `"1.26"` until Task 6 updates `qmt_pilot_db.py`. Ordinary compile/test issues are fixed in scope and re-run; escalate as a blocker ONLY if `check_app_schema_drift.sh` conflicts with frozen `app_schema_v1.sql` / `v1_4_baselineDDL` or source contradicts the approved spec.

- [ ] **Step 1: Write failing tests (`Migration0014Tests.swift`, `SettlementRequestFingerprintTests.swift`, `TrainingRecordClosingCashTests.swift`) and update Swift version assertions**

Write tests covering:
```swift
// Migration0014Tests.swift
@Test("0014 升级无损保留 v2(.m3) 与迁移前 v3(.m1) 记录与 pending，新列全 NULL 且 user_version == 12")
func upgradeFromV11_preservesLegacyAndPre0014V3WithNullVersionColumns() throws

@Test("0014 触发器与 CHECK 拦截半残配对、schema != 3 打 v1、及 v1 缺失 epoch_revision/digest/session_key/replay_session_key")
func triggersRejectHalfPairedOrInvalidVersionedRows() throws
```
```swift
// TrainingRecordClosingCashTests.swift
@Test("resolvedClosingCash：v1 精确返回 closingCash(1e20 -> 99.95)，legacy 返回 max(0, totalCapital+profit)，半残/漂移/越界抛 .dbCorrupted")
func resolvedClosingCash_enforcesStrictPairedInvariants() throws

@Test("Codable 兼容性：旧快照无 closingCash/writerVersion/replaySessionKey 时正常解码为 nil，新字段往返无损")
func codableBackwardCompatibility_decodesLegacySnapshots() throws
```
```swift
// SettlementRequestFingerprintTests.swift
@Test("SettlementRequestFingerprint：-0.0 == +0.0、1-ULP 差异敏感、画线/操作顺序敏感、编码确定性 64 位小写 hex")
func fingerprint_determinismSignedZeroAndUlpSensitivity() throws
```
Update `"1.25"` -> `"1.26"` and `11` -> `12` in the 18 existing Swift version assertion files listed above.

- [ ] **Step 2: Run tests to verify failure (Red)**

Run: `swift test --package-path ios/Contracts --filter "Migration0014Tests|SettlementRequestFingerprintTests|TrainingRecordClosingCashTests"` (or native XcodeHost `-only-testing:KlineTrainerPersistenceTests/Migration0014Tests` + `-only-testing:KlineTrainerContractsTests/SettlementRequestFingerprintTests` + `-only-testing:KlineTrainerContractsTests/TrainingRecordClosingCashTests` with `$PINNED_PACKAGES` per Test Runner Note).
Expected: FAIL (`SettlementRequestFingerprint`, `resolvedClosingCash`, `writerVersion`, `closingCash`, `0014` not defined).

- [ ] **Step 3: Implement Task 1 contracts, fingerprint, `0014` migration, and M0.1 docs**

1. Update `Models.swift`: set `public let CONTRACT_VERSION = "1.26"` and add `public enum LedgerWriterVersion { public static let v1ExactCash: Int = 1 }`.
2. Update `TrainingEpoch.swift`: add `normalizedZero(_ value: Double) -> Double` (`value == 0.0 ? 0.0 : value`) and `exactOpeningCapitalMatches(_ candidate: Double, expected: Double) -> Bool` (both finite `> 0`, `normalizedZero(candidate) == normalizedZero(expected)`), retaining `openingCapitalMatches` for legacy `.v2Legacy` / historical paths.
3. Update `AppState.swift`:
   - Add `public var closingCash: Double? = nil` and `public var writerVersion: Int? = nil` to `TrainingRecord` (optional defaults in `init`, appended to `CodingKeys` via `decodeIfPresent`/`encodeIfPresent`), and implement `resolvedClosingCash() throws -> Double` enforcing §2.2 & §2.4(1) paired invariants (`v1`: `trainingSetSchemaVersion == 3`, `epochRevision >= 1`, `closingCash >= 0 && isFinite`, `totalCapital > 0 && isFinite`, `profit == normalizedZero(closingCash - totalCapital)`, `returnRate == normalizedZero(profit / totalCapital)`, `-1.0 <= maxDrawdown && maxDrawdown <= 0.0 && maxDrawdown.isFinite`; `nil`: `closingCash == nil`, `max(0.0, normalizedZero(totalCapital + profit))`; else throw `AppError.persistence(.dbCorrupted)`).
   - Add `public var writerVersion: Int? = nil` to `PendingTraining` (optional default `nil`, appended to `CodingKeys`).
   - Add `public var writerVersion: Int? = nil` and `public var replaySessionKey: String? = nil` to `PendingReplay` (optional defaults `nil`, appended to `CodingKeys`).
4. Update `PendingReplayRepository.swift`: extend `ReplaySlotInfo` with `writerVersion: Int? = nil`, `startedAt: Int64 = 0`, `replaySessionKey: String? = nil` (default values preserve existing callers). Defer `PendingSlotCASToken` and CAS clear methods to Task 3 so Task 1 compiles cleanly without forward references.
5. Create `SettlementRequestFingerprint.swift` implementing the exact spec §4.1(2) `"v1"` binary LE frame (length-prefixed UTF-8 strings, fixed-width LE ints, `normalizedZero(x).bitPattern` as `UInt64 LE`, explicit `0x00`/`0x01` optional tags, explicit array counts, `(a) sessionKey, epochId, epochRevision`, `(b) TrainingRecord immutable scalars + feeSnapshot`, `(c) ops in input array order`, `(d) pre-remint drawings in input array order with `dr.id`, `toolType`, `panelPosition`, `isExtended`, ordered `anchors`, `revealTick`, normalized `DrawingStyle(from: dr)`) hashed with `CryptoKit.SHA256` to 64-char lowercase hex.
6. Create `AppDBMigrations+0014.swift` and register `"0014_v1.26_versioned_ledger"` at the end of `AppDBMigrations.swift`:
   - `training_records`: add `closing_cash REAL CHECK(...)`, `writer_version INTEGER CHECK(...)`, `epoch_revision INTEGER CHECK(...)`, `settlement_request_digest TEXT CHECK(...)`, plus `BEFORE INSERT` & `BEFORE UPDATE` triggers enforcing `(NEW.closing_cash IS NULL) != (NEW.writer_version IS NULL)` and `NEW.writer_version = 1 => schema == 3 AND epoch_revision >= 1 AND settlement_request_digest IS NOT NULL`.
   - `pending_training`: add `writer_version INTEGER CHECK(...)` + `BEFORE INSERT`/`BEFORE UPDATE` triggers enforcing `NEW.writer_version = 1 => schema == 3 AND session_key IS NOT NULL AND length(trim(NEW.session_key)) > 0`.
   - `pending_replay`: add `writer_version INTEGER CHECK(...)`, `replay_session_key TEXT CHECK(...)` + `BEFORE INSERT`/`BEFORE UPDATE` triggers enforcing `NEW.writer_version = 1 => schema == 3 AND replay_session_key IS NOT NULL AND length(trim(NEW.replay_session_key)) > 0`.
   - `PRAGMA user_version = 12`.
7. Update `docs/governance/m01-schema-versioning-contract.md` and `kline_trainer_modules_v1.4.md` version matrix rows (`CONTRACT_VERSION = "1.26"`, `app.sqlite = 0014_v1.26_versioned_ledger`, `M0.3 = 1.7`) and add bump log entry.

- [ ] **Step 4: Run tests and drift check (Green)**

Run:
```bash
bash scripts/check_app_schema_drift.sh
swift test --package-path ios/Contracts
```
(When nested SwiftPM sandboxing blocks `swift test`, run the Full Host native `xcodebuild test` command with `$PINNED_PACKAGES` per Test Runner Note.)
Expected: `OK: AppDBMigrations.swift schema 与 ios/sql/app_schema_v1.sql 一致` and full `KlineTrainerContractsTests` + `KlineTrainerPersistenceTests` PASS with 0 `Sources/` warnings.

- [ ] **Step 5: Commit Task 1**

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/Models/Models.swift \
  ios/Contracts/Sources/KlineTrainerContracts/Models/TrainingEpoch.swift \
  ios/Contracts/Sources/KlineTrainerContracts/AppState.swift \
  ios/Contracts/Sources/KlineTrainerContracts/Persistence/PendingReplayRepository.swift \
  ios/Contracts/Sources/KlineTrainerContracts/Persistence/SettlementRequestFingerprint.swift \
  ios/Contracts/Sources/KlineTrainerPersistence/Internal/AppDBMigrations.swift \
  ios/Contracts/Sources/KlineTrainerPersistence/Internal/AppDBMigrations+0014.swift \
  docs/governance/m01-schema-versioning-contract.md \
  kline_trainer_modules_v1.4.md \
  ios/Contracts/Tests/
git commit -m "feat(ledger): add versioned ledger models, 0014 migration, and request fingerprint"
```

---

### Task 2: Shared Pure-Value `LedgerKernel` & `TrainingEngine` / `ReviewLedger` Convergence (C1–C7)

**Files:**
- Create: `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/LedgerKernel.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/TradeCalculator.swift:179-188`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/PositionManager.swift:75-96`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingEngine.swift:415-568,1265-1425`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/ReviewLedger.swift:16-74`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/PendingSlotCleaner.swift:285-308`
- Test:
  - Create: `ios/Contracts/Tests/KlineTrainerContractsTests/TrainingEngine/LedgerKernelTests.swift`
  - Create: `ios/Contracts/Tests/KlineTrainerContractsTests/TrainingEngine/TrainingEngineVersionedLedgerTests.swift`
  - Create: `ios/Contracts/Tests/KlineTrainerContractsTests/TrainingEngine/ReviewLedgerV3Tests.swift`

**Interfaces:**
- Consumes: `LedgerWriterVersion`, `LedgerNumericBounds.normalizedZero`, `TrainingRecord`, `TradeCalculator`, `PositionManager`, `DrawdownAccumulator`, `FeeSnapshot`, `TradeOperation`
- Produces:
  - `public enum LedgerSemanticMode: Equatable, Sendable { case v2Legacy, m1HistoricalRead, v3Versioned }`
  - `public enum EquityValuation: Equatable, Sendable { case finite(Double), unavailable }`
  - `public enum LedgerFailureReason: Equatable, Sendable { case dbCorrupted, invalidPlayableBounds, invalidFeeSnapshot, negativeCashOnForceClose, insufficientCash, insufficientHolding, arithmeticOverflow, nonFiniteTerminalMetrics }`
  - `public struct LedgerReplayResult: Equatable, Sendable` (`cash: Double`, `position: PositionManager`, `drawdown: DrawdownAccumulator`, `buyCount: Int`, `sellCount: Int`, `finalEquity: EquityValuation`)
  - `public struct VerifiedSettlementMetrics: Equatable, Sendable` (`openingCapital: Double`, `closingCash: Double`, `profit: Double`, `returnRate: Double`, `buyCount: Int`, `sellCount: Int`)
  - `public enum LedgerKernel`:
    - `static func mode(forSchemaVersion schemaVersion: Int, writerVersion: Int?) -> LedgerSemanticMode`
    - `static func validateOperation(_ op: TradeOperation, cash: Double, position: PositionManager, feeSnapshot: FeeSnapshot, startTick: Int, cutoffTick: Int, mode: LedgerSemanticMode) -> Result<(nextCash: Double, nextPosition: PositionManager), LedgerFailureReason>`
    - `static func evaluateAtomicTickSchedule(openingCapital: Double, feeSnapshot: FeeSnapshot, ops: [TradeOperation], allCandles: [Period: [KLineCandle]], startTick: Int, cutoffTick: Int, maxTick: Int, mode: LedgerSemanticMode) -> Result<LedgerReplayResult, LedgerFailureReason>`
    - `static func evaluateSettlement(openingCapital: Double, closingCash: Double, feeSnapshot: FeeSnapshot, ops: [TradeOperation], allCandles: [Period: [KLineCandle]], startTick: Int, terminalTick: Int, maxTick: Int, drawdown: DrawdownAccumulator, mode: LedgerSemanticMode) -> Result<(profit: Double, returnRate: Double, maxDrawdownRatio: Double), LedgerFailureReason>`
    - `static func verifyExactSettlementWithoutCandles(record: TrainingRecord, ops: [TradeOperation], expectedOpeningCapital: Double) -> Result<VerifiedSettlementMetrics, LedgerFailureReason>`
    - `static func valuation(cash: Double, shares: Int, markPrice: Double) -> EquityValuation`
  - `TrainingEngine`: `ledgerMode: LedgerSemanticMode`, `currentEquityValuation: EquityValuation`, `lastForceCloseFailure: LedgerFailureReason?`

**Staged Checkpoint & Failure Exit:** After Task 2, all pure arithmetic & engine tests (C1–C7, `startTick` lower bound, atomic-tick step equivalence, zero-op, negative force close atomic rejection) pass in Host/XcodeHost without touching DB/Coordinator. Fix any in-scope test/code regressions before committing; escalate as a blocker ONLY if `.v2Legacy` / approved spec invariants conflict materially.

- [ ] **Step 1: Write failing tests for C1–C7, `startTick` lower bound, atomic-tick schedule, and engine pre-mutation**

Write tests covering:
```swift
// LedgerKernelTests.swift
@Test("C1: 1e20 buy 1_000_000 @ 1e14 then sell @ 0.0001 yields exact closingCash == 99.95, and @ 0.02 yields 19990.0")
func c1_largeOpeningExactResidualCash()

@Test("C2: 100 @ 0.01 with minCommission=5 stampDuty=0.0005 rejects cash=2.0(.negativeCashOnForceClose) and accepts cash=10.0 -> 5.9995")
func c2_negativeProceedsAndForceCloseCashBoundary()

@Test("C3 & C4: rejects 100000.nextDown / 5e-7 drift; preserves 2^40 -> 7*2^35 + 2^-14 and ¥64 small balance with full 53-bit mantissa")
func c3_c4_exactEqualityAndMantissaPreservation()

@Test("C5: penultimate flat into 1e306 terminal bar settles cleanly; 0 ops at terminal tick is valid")
func c5_penultimateFlatAndZeroOpsValid()

@Test("C6: multi-step jump equals single-step drawdown bit-for-bit; same-tick ops deterministic; 1e308 MTM returns .unavailable and skips drawdown; bad peak=0.5/dd=1e308 fails")
func c6_atomicTickScheduleOverflowAndDrawdownDomain()

@Test("C7 & startTick: rejects ops before startTick (even when cutoffTick > startTick), rejects future ops > cutoffTick without pre-filtering, rejects negative/NaN feeSnapshot without sanitizing")
func c7_playableLowerBoundAndNoPreFiltering()

@Test("verifyExactSettlementWithoutCandles: 验证全部 ops/FeeSnapshot、normalizedZero、exact buyCount/sellCount、shares==0、closing==replayedCash、零op需原样开局余额且禁0元伪造")
func verifyExactSettlementWithoutCandles_rejectsForgedOpsFeesCountsOpenSharesAndClosingDrift()
```
```swift
// TrainingEngineVersionedLedgerTests.swift
@Test("buy/sell/forceCloseIfEnded/forceCloseManually in .v3Versioned rollback atomically on failure; tierForFraction(greatestFiniteMagnitude) never traps; 1500 @ greatestFiniteMagnitude fails cleanly")
func engine_preMutationRollbackAndOverflowGuards()
```
```swift
// ReviewLedgerV3Tests.swift
@Test("ReviewLedger.state in .v3Versioned validates full ops sequence before step t, verifies frozen fee constants, and surfaces .unavailable MTM without false .dbCorrupted")
func reviewLedgerV3_fullSequenceValidationAndUnavailableMTM()
```

- [ ] **Step 2: Run tests to verify failure (Red)**

Run: `swift test --package-path ios/Contracts --filter "LedgerKernelTests|TrainingEngineVersionedLedgerTests|ReviewLedgerV3Tests"` (or native scoped `-only-testing:KlineTrainerContractsTests/<Suite>` with `$PINNED_PACKAGES` per Test Runner Note).
Expected: FAIL (`LedgerKernel` and `.v3Versioned` behavior not defined).

- [ ] **Step 3: Implement `LedgerKernel`, `TradeCalculator`, `PositionManager`, `TrainingEngine`, `ReviewLedger`, and `PendingSlotCleaner.buildSettlementRecord`**

1. Create `LedgerKernel.swift`:
   - Enforce `0 <= startTick <= cutoffTick <= maxTick` (via `TrainingEngine.startTick(forStartDatetime:in:)` & atomic candle `maxTick`), valid raw `feeSnapshot` (`commissionRate.isFinite && commissionRate >= 0.0`) without `sanitizedForLegacyCorruption()`.
   - Validate ALL ops upfront (no pre-filter): `startTick <= op.globalTick <= cutoffTick`, stable sort by `(op.globalTick, arrayIndex)`.
   - Exact left-associative arithmetic matching Swift `TradeCalculator` & Python `sync_settled_models.py`: `(notional - expectedCommission) - expectedStamp`, allowing negative `expectedProceeds` on sell iff `cash + expectedProceeds >= 0.0 && isFinite`.
   - Implement exact atomic-tick MTM & post-op MTM schedule: initialize at `startTick`, run any `startTick` ops + post-op MTM; for each `tau` in `(prevTick + 1)...cutoffTick`, run arrival MTM (`close(tau)`) then each op at `tau` followed by post-op MTM (`close(tau)`). Skip `DrawdownAccumulator.update` when `valuation(...) == .unavailable`, leaving `peakCapital >= openingCapital > 0` intact.
   - In `evaluateSettlement(..., feeSnapshot: ...)`: require valid `feeSnapshot`, replay full ops with left-associative arithmetic checking terminal `position.shares == 0`, `normalizedZero(replayedCash) == normalizedZero(closingCash)`, `DrawdownAccumulator` domain (`peakCapital.isFinite && peakCapital >= openingCapital > 0`, `0 <= maxDrawdown <= peakCapital`), and finite `profit = normalizedZero(closingCash - openingCapital)`, `returnRate = normalizedZero(profit / openingCapital)`, `maxDrawdownRatio in [-1.0, 0.0]`.
   - Implement `verifyExactSettlementWithoutCandles(record:ops:expectedOpeningCapital:)` (pure value, zero DB/K-line/file I/O, callable safely inside DB write transactions): validate `record.writerVersion == 1`, `record.trainingSetSchemaVersion == 3`, `(record.epochRevision ?? 0) >= 1`, exact opening `exactOpeningCapitalMatches`, valid `record.feeSnapshot`, ALL `ops` (`0 <= op.globalTick <= record.finalTick`, exact fee/totalCost equations, non-negative intermediate cash/shares), exact `replayedBuyCount == record.buyCount` and `replayedSellCount == record.sellCount`, terminal `position.shares == 0`, `normalizedZero(replayedCash) == normalizedZero(record.closingCash)`, zero-op rule (`ops.isEmpty => normalizedZero(closingCash) == normalizedZero(expectedOpeningCapital) && record.buyCount == 0 && record.sellCount == 0 && maxDrawdown == 0.0`), and exact `profit`/`returnRate`/`maxDrawdown` bounds (matching Python `sync_settled_models.py:616-622`).
2. Update `TradeCalculator.tierForFraction(_ fraction: Double)`: guard `fraction.isFinite` and clamp `max(0.0, min(1.0, fraction))` before `Int(...)` so `Double.greatestFiniteMagnitude` / `NaN` / `Inf` cannot trap.
3. Update `PositionManager.buy`: check `(newAverage * Double(combinedShares)).isFinite` and `PositionManager.invariantsHold(...)` before mutating `shares`/`averageCost`/`totalInvested`.
4. Update `TrainingEngine.swift`:
   - Accept `ledgerMode: LedgerSemanticMode = .v2Legacy` in `TrainingEngine.make` (default preserves existing callers).
   - Expose `currentEquityValuation: EquityValuation` and `lastForceCloseFailure: LedgerFailureReason?`.
   - In `.v3Versioned`: `buy`, `sell`, `performForceClose` validate candidate state via `LedgerKernel` BEFORE mutating `cashBalance`, `position`, `markers`, or `tradeOperations`; `performForceClose` refuses `newCash < 0` with `lastForceCloseFailure = .negativeCashOnForceClose` leaving position/cash intact (`forceCloseManually()` returns `false`, `isSettlementSafe` checks `currentEquityValuation` finite `>= 0` & `returnRate.isFinite`); `advanceAndAccount` runs `LedgerKernel`'s exact atomic-tick schedule over `(prevTick + 1)...newTick` (passing `startTick`), skipping `drawdown.update` when `.unavailable`.
5. Update `ReviewLedger.swift`: add `.v3Versioned` / `.m1HistoricalRead` overload (preserving existing `.v2Legacy` signature) that delegates to `LedgerKernel` (validating ALL ops upfront, verifying frozen `FeeSnapshot` + `TradeCalculator` constants, returning optional/unavailable valuation when MTM overflows at intermediate tick `t` while keeping terminal state finite).
6. Update `PendingSlotCleaner.buildSettlementRecord`: when `engine.ledgerMode == .v3Versioned`, set `closingCash: LedgerNumericBounds.normalizedZero(engine.cashBalance)`, `writerVersion: LedgerWriterVersion.v1ExactCash`, `profit: LedgerNumericBounds.normalizedZero(engine.cashBalance - starting)`, `returnRate: LedgerNumericBounds.normalizedZero((engine.cashBalance - starting) / starting)`.

- [ ] **Step 4: Run tests to verify pass (Green)**

Run: `swift test --package-path ios/Contracts --filter "LedgerKernelTests|TrainingEngineVersionedLedgerTests|ReviewLedgerV3Tests|TradeCalculatorTests|PositionManagerTests|ReviewLedgerTests"` (or native scoped `-only-testing` with `$PINNED_PACKAGES` per Test Runner Note).
Expected: PASS (0 failures, 0 `Sources/` warnings).

- [ ] **Step 5: Commit Task 2**

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/LedgerKernel.swift \
  ios/Contracts/Sources/KlineTrainerContracts/TradeCalculator.swift \
  ios/Contracts/Sources/KlineTrainerContracts/PositionManager.swift \
  ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingEngine.swift \
  ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/ReviewLedger.swift \
  ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/PendingSlotCleaner.swift \
  ios/Contracts/Tests/KlineTrainerContractsTests/TrainingEngine/
git commit -m "feat(ledger): add shared LedgerKernel and converge TrainingEngine and ReviewLedger"
```

---

### Task 3: `DefaultAppDB` Atomic Finalization, Commit-Order Folding, Raw CAS & `replaySessionKey`

**Files:**
- Create: `ios/Contracts/Sources/KlineTrainerContracts/Persistence/PendingSlotCASToken.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Persistence/RecordRepository.swift:4-21` (`loadRecordBundleRawFees(id:)`)
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Persistence/SessionFinalizationPort.swift:11-16`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Persistence/AcceptanceJournalDAO.swift:74-78` (`AppDB` inherits `SessionReceiptReconciliationPort` via `SessionFinalizationPort`)
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Persistence/PendingTrainingRepository.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Persistence/PendingReplayRepository.swift`
- Create: `ios/Contracts/Sources/KlineTrainerPersistence/Internal/RawSQLiteRowEncoder.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerPersistence/Internal/RecordRepositoryImpl.swift:9-230`
- Modify: `ios/Contracts/Sources/KlineTrainerPersistence/Internal/EpochRepositoryImpl.swift:127-260`
- Modify: `ios/Contracts/Sources/KlineTrainerPersistence/Internal/PendingTrainingRepositoryImpl.swift:1-101`
- Modify: `ios/Contracts/Sources/KlineTrainerPersistence/Internal/PendingReplayRepositoryImpl.swift:1-137`
- Modify: `ios/Contracts/Sources/KlineTrainerPersistence/Internal/PendingPeriodStateSidecar.swift:1-102`
- Modify: `ios/Contracts/Sources/KlineTrainerPersistence/DefaultAppDB.swift:99-235`
- Modify: `ios/Contracts/Sources/KlineTrainerPersistence/DebugFixtures/AppContainer+DebugSeed.swift:60-120`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/PreviewFakes/InMemoryAppLedger.swift:120-260`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/PreviewFakes/InMemoryFakes.swift:76-270,425-510`
- Modify (`RecordRepository` & `SessionFinalizationPort` test conformers):
  - `ios/Contracts/Tests/KlineTrainerContractsTests/TrainingSessionPersistenceTests.swift:380-385` (`StubFinalization` explicit `SessionFinalizationPort` + `SessionReceiptReconciliationPort` conformance)
  - `ios/Contracts/Tests/KlineTrainerContractsTests/App/AppRouterEpochsTests.swift:77-80` (`ControlledEpochRepo` delegates `loadRecordBundleRawFees(id:)` to `base`)
  - `ios/Contracts/Tests/KlineTrainerContractsTests/AppRouterAnalyticsTests.swift:33-36` (`BlockingRecordRepository` fail-closed `loadRecordBundleRawFees(id:)` stub)
  - `ios/Contracts/Tests/KlineTrainerContractsTests/InMemoryDBFakesTests.swift:131-145` & `TrainingSessionCoordinatorTests.swift:36-43` (keep minimal 4-method `RecordRepository` test stubs; verify fail-closed default extension throws `.internalError` on `loadRecordBundleRawFees(id:)` without falling back to sanitized `loadRecordBundle`)
- Test:
  - Create: `ios/Contracts/Tests/KlineTrainerPersistenceTests/SessionFinalizationVersionedTests.swift`
  - Create: `ios/Contracts/Tests/KlineTrainerPersistenceTests/RawPendingCASTests.swift`
  - Create: `ios/Contracts/Tests/KlineTrainerPersistenceTests/ClockRollbackLedgerOrderTests.swift`
  - Create: `ios/Contracts/Tests/KlineTrainerPersistenceTests/PendingReplayKeyIsolationTests.swift`

**Interfaces:**
- Consumes: `SettlementRequestFingerprint`, `TrainingRecord.resolvedClosingCash()`, `LedgerNumericBounds.exactOpeningCapitalMatches`, `LedgerKernel`
- Produces:
  - `RecordRepository`: `func loadRecordBundleRawFees(id: Int64) throws -> (TrainingRecord, [TradeOperation], [DrawingObject])` (reuses `RecordRepositoryImpl.loadRecordBundle(_:id:sanitizeLegacyFees: false)` in single read transaction without extra query/TOCTOU/provenance column; default extension throws fail-closed `AppError.internalError` mirroring `loadTradeOperations`, NEVER falling back to sanitized `loadRecordBundle`)
  - `public enum FinalizationReceiptStatus: Equatable, Sendable` (`case matched(recordId: Int64, closingCash: Double?, authoritativeTotalCapital: Double)`, `case absent`, `case mismatched` — pure read-only result; query/corruption throws `AppError` as the 4th outcome `readFailure`; never exposes persisted digest)
  - `public protocol SessionReceiptReconciliationPort: Sendable`:
    - `func reconcileFinalizationReceipt(record: TrainingRecord, ops: [TradeOperation], drawings: [DrawingObject], sessionKey: String) throws -> FinalizationReceiptStatus` (must perform ZERO writes/inserts/deletes on `.absent`; no default protocol extension allowed)
  - `public protocol SessionFinalizationPort: SessionReceiptReconciliationPort, Sendable` (static inheritance across `AcceptanceJournalDAO.swift` `AppDB`, `DefaultAppDB`, `InMemorySessionFinalizationPort`, `TrainingSessionPersistenceTests.StubFinalization` — zero optional runtime casting)
  - `public enum PendingSlotKind: String, Equatable, Sendable { case normal, replay }`
  - `public struct PendingSlotCASToken: Equatable, Hashable, Sendable { public let kind: PendingSlotKind; public let sha256: String }`
  - `public struct PendingTrainingDiagnostic: Equatable, Sendable` (raw metadata + `writerVersion` + `casToken` + optional decoded `PendingTraining` + raw pre-0014 v3 fields when `JSONDecoder` fails or fee negative)
  - `public struct PendingReplayDiagnostic: Equatable, Sendable` (raw `recordId`, `startedAt`, `replaySessionKey`, `writerVersion`, `trainingSetFilename`, `trainingSetSchemaVersion`, `casToken`)
  - `public protocol PendingSlotDiagnosticsPort: Sendable`:
    - `func inspectPendingTrainingDiagnostic() throws -> PendingTrainingDiagnostic?`
    - `func inspectPendingReplayDiagnostic() throws -> PendingReplayDiagnostic?`
    - `func upgradePre0014V3PendingAtomically(expectedCasToken: PendingSlotCASToken, upgradedDrawdown: DrawdownAccumulator) throws -> PendingTraining`
    - `func upgradePre0014V3ReplayAtomically(expectedCasToken: PendingSlotCASToken, upgradedDrawdown: DrawdownAccumulator, newReplaySessionKey: String) throws -> PendingReplay`
  - `PendingTrainingRepository`: `clearPending(ifCASToken token: PendingSlotCASToken) throws -> Bool`
  - `PendingReplayRepository`: `clearReplay(ifReplaySessionKey key: String) throws -> Bool`, `clearReplay(ifCASToken token: PendingSlotCASToken) throws -> Bool`
  - `EpochRepositoryImpl.verifyIdempotentRecordMatch(db:existingRow:candidate:ops:drawings:sessionKey:)` (internal GRDB verifier shared by `finalizeSession` & `DefaultAppDB.reconcileFinalizationReceipt`)

**Staged Checkpoint & Failure Exit:** After Task 3, all `DefaultAppDB` persistence, raw 5-storage-class CAS, `draw_uuid` remint + post-settlement/epoch-switch idempotent retry, commit-order `id` folding, `replaySessionKey` isolation, and `InMemory` parity tests pass in Host/XcodeHost. Fix ordinary regressions within Task 3 scope and re-run; escalate only on unresolvable spec/contract conflicts.

- [ ] **Step 1: Write failing tests for Task 3 persistence & CAS**

Write tests covering:
```swift
// SessionFinalizationVersionedTests.swift
@Test("延迟提交后幂等重试：draw_uuid 碰撞重铸后 + 后续多局结算 + 切换/重置 Epoch + 无 pending 行时原请求重试精确通过且不回滚 settings.total_capital")
func finalize_idempotentRetryAfterDrawUuidRemintSubsequentSettlementAndEpochSwitch() throws

@Test("同 key 身份失配与伪造流水拒绝：篡改 closingCash/writerVersion/finalTick/feeSnapshot/ops/drawings/epochRevision、伪造 buyCount/sellCount(含零交易伪造数量与交换数量)、未平仓 shares>0、replayedCash != closingCash 一律在写前拒绝且零入库零改余额")
func finalize_sameKeyMismatchAndForgedLedgerRejectedBeforeWrites() throws

@Test("零交易直结：ops == [] 且无 pending 行，要求 closingCash == openingCapital、buyCount==0、sellCount==0 且 maxDrawdown == 0.0；伪造 ops == [] 且 closingCash = 0.0 或 buyCount=1 被拒")
func finalize_zeroOpsWithoutPriorPending_requiresUnchangedOpeningAndRejectsZeroForging() throws

@Test("合法有效亏损全亏清仓：真实卖出与费用 ops 精确归零至 closingCash == 0.0(shares==0) 并写入 settings.total_capital = 0.0")
func finalize_validSellOpsToExactZeroClosingCash_updatesActiveBalanceToZero() throws

@Test("Contracts 收据核对端口 SessionReceiptReconciliationPort：absent 零写入零删槽、matched 含当前 active 0.0 余额与不泄哈希、mismatched、读库异常四态精确收敛")
func reconcileFinalizationReceipt_fourOutcomesZeroWriteOnAbsentAndNoDigestLeak() throws
```
```swift
// RawPendingCASTests.swift
@Test("Raw CAS 编码全部 5 种 SQLite 存储类别(NULL/INT64/REAL/TEXT/BLOB，含 TEXT 列注入 BLOB) 与 sidecar，严格区分类型与空值，不误删另一槽")
func rawCAS_allFiveSqliteStorageClassesAndSidecarIsolation() throws
```
```swift
// ClockRollbackLedgerOrderTests.swift
@Test("时钟倒拨混合记录：id=1(createdAt=2000,1e20) -> id=2(createdAt=1000,99.95)：statistics/activeBalance 按提交序 id 折叠 99.95，listRecords 保持 createdAt DESC")
func clockRollback_causalIdOrderVsDisplayTimestampOrder() throws
```
```swift
// PendingReplayKeyIsolationTests.swift
@Test("同秒同 recordId 新 Replay 生成新 replaySessionKey：旧 sidecar/旧 key/nil clearReplay 均不能命中新槽，新 key 精确清理；CAS 升级绑定原记录原始费率/本金且失配/损坏零改动")
func replaySessionKey_isolatesSameSecondReplacement_andAtomicUpgradeValidatesSource() throws

@Test("GRDB 持久化负费率 pre-0014 .m1 源读隔离：loadRecordBundle/listRecords 照常清洗为 0.0，loadRecordBundleRawFees 同行同事务直返原始负费率 -0.001；v1 畸形费率双双拒收 .dbCorrupted；InMemory 对等")
func loadRecordBundleRawFees_distinguishesPre0014NegativeFeeFromSanitizedLegacyRead() throws

@Test("全量 schema3 pending_training/pending_replay (含 writerVersion==nil 与 1) 原始解码守卫：loadPending/loadReplay 禁预先清洗并校验原始非负有限费率（负费率零改动抛 .dbCorrupted）；schema2 保留 legacy 清洗；InMemory 对等")
func schema3PendingLoaders_stopPreSanitizingAndRejectRawNegativeFeesWithoutMutation() throws
```

- [ ] **Step 2: Run tests to verify failure (Red)**

Run: `swift test --package-path ios/Contracts --filter "SessionFinalizationVersionedTests|RawPendingCASTests|ClockRollbackLedgerOrderTests|PendingReplayKeyIsolationTests"` (or native scoped `-only-testing:KlineTrainerPersistenceTests/<Suite>` with `$PINNED_PACKAGES` per Test Runner Note).
Expected: FAIL (`PendingSlotCASToken`, `replaySessionKey` persistence, raw CAS, `closing_cash` columns not wired).

- [ ] **Step 3: Implement Task 3 persistence repositories, Raw CAS encoder, and `InMemory` parity**

1. Update `RecordRepository.swift`, `SessionFinalizationPort.swift`, `AcceptanceJournalDAO.swift` (`AppDB`), & create `PendingSlotCASToken.swift`:
   - In `RecordRepository.swift`: add `func loadRecordBundleRawFees(id: Int64) throws -> (TrainingRecord, [TradeOperation], [DrawingObject])` with a fail-closed default extension throwing `AppError.internalError(module: "RecordRepository", detail: "loadRecordBundleRawFees(id:) unimplemented")` (mirroring `loadTradeOperations(recordIds:)`; NEVER delegating to sanitized `loadRecordBundle(id:)`).
   - In `SessionFinalizationPort.swift`: add `FinalizationReceiptStatus` (`.matched(recordId: Int64, closingCash: Double?, authoritativeTotalCapital: Double)`, `.absent`, `.mismatched`) and `SessionReceiptReconciliationPort.reconcileFinalizationReceipt(record:ops:drawings:sessionKey:)` (pure read-only lookup, NEVER writing/inserting/deleting on `.absent` and NEVER exposing persisted `settlement_request_digest` outward; DB read/corruption errors throw as the 4th outcome `readFailure`), and make `SessionFinalizationPort: SessionReceiptReconciliationPort, Sendable` (NO default protocol extension).
   - Verify `AcceptanceJournalDAO.swift` (`typealias AppDB = ... & SessionFinalizationPort`) automatically propagates static conformance to `AppContainer.db` / `AppContainer+DebugSeed` without breaking existing call sites.
   - In `PendingSlotCASToken.swift`: define `PendingSlotKind`, `PendingSlotCASToken`, `PendingTrainingDiagnostic`, `PendingReplayDiagnostic`, and `PendingSlotDiagnosticsPort` (including both `upgradePre0014V3PendingAtomically(...) -> PendingTraining` and `upgradePre0014V3ReplayAtomically(expectedCasToken:upgradedDrawdown:newReplaySessionKey:) -> PendingReplay`), plus add `clearPending(ifCASToken:)` / `clearReplay(ifReplaySessionKey:)` / `clearReplay(ifCASToken:)` to repository protocols.
2. Create `RawSQLiteRowEncoder.swift`:
   - Read raw `sqlite3_value` / GRDB `DatabaseValue.storage` across all column names of `pending_training` (19 columns) and `pending_replay` (18 columns), encoding explicit type tags `0x00` (`null`), `0x01` + `Int64` LE (`int64`), `0x02` + `Double.bitPattern` LE (`double`), `0x03` + `UInt32 LE len + UTF-8` (`string`), `0x04` + `UInt32 LE len + bytes` (`blob`), plus sidecar key name and raw `settings` presence tag + raw value bytes. Hash with `CryptoKit.SHA256` to produce `PendingSlotCASToken`.
3. Update `RecordRepositoryImpl.swift` & `DefaultAppDB.swift`:
   - Compute `SettlementRequestFingerprint.digest(...)` BEFORE `draw_uuid` remint when `record.writerVersion == 1`.
   - `INSERT INTO training_records` includes `closing_cash`, `writer_version`, `epoch_revision`, `settlement_request_digest` (all `NULL` when `writerVersion == nil`).
   - Parameterize `recordFromRow(_ row: Row, sanitizeLegacyFees: Bool = true)` and `loadRecordBundle(_ db: Database, id: Int64, sanitizeLegacyFees: Bool = true)`:
     - When `writerVersion == 1`: NEVER call `.sanitizedForLegacyCorruption()` regardless of `sanitizeLegacyFees`; throw `.dbCorrupted` if raw `feeSnapshot` invalid (`!commissionRate.isFinite || commissionRate < 0.0`), and validate `resolvedClosingCash()`.
     - When `writerVersion == nil` & `sanitizeLegacyFees == true` (existing `loadRecordBundle(id:)`, `listRecords(limit:)`, Review, etc.): retain exact existing `.sanitizedForLegacyCorruption()` behavior (`RecordRepositoryImpl.swift:198`).
     - When `writerVersion == nil` & `sanitizeLegacyFees == false` (`DefaultAppDB.loadRecordBundleRawFees(id:)` single read transaction over the SAME persisted `training_records`/`trade_operations`/`drawings` rows — zero extra query/TOCTOU/provenance column): decode `fee_snapshot` JSON strictly (`try jsonDecode(feeJSON, as: FeeSnapshot.self)`) WITHOUT calling `.sanitizedForLegacyCorruption()` so persisted raw negative/non-finite fees surface verbatim to Replay classification!
   - `statistics`: query `ORDER BY id DESC LIMIT 1` and compute `resolvedClosingCash()` (rejecting corrupted rows fail-closed).
4. Update `EpochRepositoryImpl.swift` & `DefaultAppDB.swift`:
   - Implement shared `verifyIdempotentRecordMatch` checking `existing.writerVersion == record.writerVersion`, `v1` digest + all immutable columns vs legacy same-key comparator; implement `DefaultAppDB.reconcileFinalizationReceipt(...)` in `dbQueue.read` calling `verifyIdempotentRecordMatch` + `authoritativeActiveCapital` (returning `.matched`/`.absent`/`.mismatched`, throwing on DB error, performing zero writes). On match in `finalizeSession`, conditionally clear `pending_training` iff `pendingKey == sessionKey`, never roll back `settings.total_capital`, and return `(existingId, try authoritativeActiveCapital(db, activeEpoch: active))` (supporting `0.0` active capital and `allows_missing_total_capital == 1`).
   - On new insert inside `dbQueue.write` (`finalizeSession`): verify `record.epochRevision == active.revision` and obtain `canonicalOpening`; for `v1`: invoke `LedgerKernel.verifyExactSettlementWithoutCandles(record: record, ops: ops, expectedOpeningCapital: canonicalOpening)` BEFORE any SQLite insert or `settings.total_capital` update (replaying ALL `ops` with `record.feeSnapshot`, enforcing exact `replayedBuyCount == record.buyCount` and `replayedSellCount == record.sellCount`, terminal `shares == 0`, `closingCash == replayedCash`, zero-op `closingCash == canonicalOpening` & `buyCount == 0 && sellCount == 0`, finite `profit`/`returnRate`/bounded `maxDrawdown`, with ZERO K-line file I/O under DB lock); reject `writerVersion == nil` on `.m1` (`schemaVersion == 3`) unless matching a pre-0014 `pending_training` row (`pendingRow.session_key == sessionKey && pendingRow.writer_version == nil && pendingRow.training_set_schema_version == 3`) that satisfies legacy B3 tolerance + zero-cash-loss continuity; write `settings.total_capital = nextBalance` (`0.0` allowed verbatim).
   - `statistics(epochId:)`: keep `ORDER BY id DESC LIMIT 1` and read `resolvedClosingCash()`.
5. Update `PendingTrainingRepositoryImpl` (`:62-63`), `PendingReplayRepositoryImpl` (`:75-76`), `PendingPeriodStateSidecar`, and `DefaultAppDB`:
   - Read `schemaVersion = row["training_set_schema_version"] ?? 2` FIRST in `loadPending` (`PendingTrainingRepositoryImpl.swift:62-63`) and `loadReplay` (`PendingReplayRepositoryImpl.swift:75-76`)!
   - When `schemaVersion == 3` (**ALL `.m1` rows — both `writerVersion == 1` AND pre-0014 `writerVersion == nil`**): decode raw `FeeSnapshot` WITHOUT calling `.sanitizedForLegacyCorruption()`, and validate `fee.commissionRate.isFinite && fee.commissionRate >= 0.0` (throwing `.dbCorrupted` BEFORE any resume or CAS, with ZERO row/sidecar mutation on failure!).
   - When `schemaVersion == 2` (`.m3`): retain existing `.sanitizedForLegacyCorruption()` behavior (`FeeSnapshotSanitizeTests` stays green).
   - Persist/read `writer_version` and `replay_session_key`; `ReplayEnvelope` includes `replaySessionKey: String?` enforcing strict `nil` vs non-empty equality; implement `clearPending(ifCASToken:)`, `clearReplay(ifReplaySessionKey:)`, `clearReplay(ifCASToken:)`, and `PendingSlotDiagnosticsPort`:
     - `inspectPendingTrainingDiagnostic` & `inspectPendingReplayDiagnostic` read raw SQLite columns (`RawSQLiteRowEncoder`) + raw undecoded/raw-decoded `FeeSnapshot` cleanly without clearing `schemaVersion == 3` dirty rows;
     - `upgradePre0014V3PendingAtomically`: single `dbQueue.write` verifying `Raw CAS` token over `pending_training` + sidecar, decoding `fee_snapshot` RAW without sanitization and rejecting non-finite/`< 0.0` pending fees before updating `writer_version = 1` + `drawdown_json`;
     - `upgradePre0014V3ReplayAtomically(expectedCasToken:upgradedDrawdown:newReplaySessionKey:)`: single `dbQueue.write` verifying `Raw CAS` token over `pending_replay` (18 columns) + `replay` sidecar, decoding BOTH `pending_replay.fee_snapshot` RAW (zero sanitization!) AND `training_records(id = row.recordId)` with **`RecordRepositoryImpl.recordFromRow(targetRow, sanitizeLegacyFees: false)` (RAW unsanitized source)**, enforcing `schemaVersion == 3`, existing `writer_version IS NULL`, non-empty `newReplaySessionKey`, finite bounded `upgradedDrawdown`, valid raw `target.feeSnapshot` & valid raw `pendingFee`, `pendingFee == target.feeSnapshot` (full equality incl. `minCommissionEnabled`), `trainingSetFilename`, `trainingSetSchemaVersion`, `exactOpeningCapitalMatches(row.accumulatedCapital, expected: target.totalCapital)`, then atomically updating `pending_replay` (`writer_version = 1`, `replay_session_key`, `drawdown_json`) + owner-bound `ReplayEnvelope` sidecar (`newReplaySessionKey`, `recordId`, `startedAt`) — zero mutation on CAS mismatch, negative/invalid raw source or pending fee, source mismatch, or corrupt record.
6. Update `AppContainer+DebugSeed.swift`, `InMemoryAppLedger.swift`, `InMemoryFakes.swift` (`InMemoryRecordRepository`, `InMemoryPendingTrainingRepository`, `InMemoryPendingReplayRepository`, `InMemorySessionFinalizationPort`, etc.), and test conformers (`TrainingSessionPersistenceTests.StubFinalization`, `AppRouterEpochsTests.ControlledEpochRepo`, `AppRouterAnalyticsTests.BlockingRecordRepository`; preserve fail-closed behavior on bare `InMemoryDBFakesTests.BareRepo` & `TrainingSessionCoordinatorTests.Stub`):
   - Mirror `loadRecordBundleRawFees(id:)` alongside sanitized `loadRecordBundle(id:)` in `InMemoryAppLedger` / `InMemoryRecordRepository` (preserving raw legacy `feeSnapshot` in memory, sanitizing on `loadRecordBundle`/`listRecords` for `writerVersion == nil`, and returning exact raw unsanitized record in `loadRecordBundleRawFees`), mirror `schemaVersion == 3` raw `FeeSnapshot` validation without pre-sanitizing vs `schemaVersion == 2` legacy sanitization in `InMemoryPendingTrainingRepository` & `InMemoryPendingReplayRepository`, implement explicit `loadRecordBundleRawFees(id:)` delegation/fail-closed stub on `ControlledEpochRepo` & `BlockingRecordRepository`, statically implement `SessionReceiptReconciliationPort` (`failNextReconcile: AppError?` on `InMemorySessionFinalizationPort` and explicit `StubFinalization`), invoke `LedgerKernel.verifyExactSettlementWithoutCandles` inside `finalizeLocked`, mirror `SettlementRequestFingerprint`, `closingCash`, `writerVersion`, `epochRevision`, `replaySessionKey`, commit-order `id` statistics, `PendingSlotCASToken`, and both `upgradePre0014V3PendingAtomically` / `upgradePre0014V3ReplayAtomically` (keeping v2 debug seed fixtures `writerVersion == nil`).

- [ ] **Step 4: Run tests to verify pass (Green)**

Run: `swift test --package-path ios/Contracts --filter "SessionFinalizationVersionedTests|RawPendingCASTests|ClockRollbackLedgerOrderTests|PendingReplayKeyIsolationTests|EpochLedgerIntegrationTests|SessionFinalizationPortTests|FeeSnapshotSanitizeTests"` (or native scoped `-only-testing` with `$PINNED_PACKAGES` per Test Runner Note).
Expected: PASS (0 failures, 0 `Sources/` warnings).

- [ ] **Step 5: Commit Task 3**

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/Persistence/ \
  ios/Contracts/Sources/KlineTrainerContracts/PreviewFakes/ \
  ios/Contracts/Sources/KlineTrainerPersistence/ \
  ios/Contracts/Tests/KlineTrainerPersistenceTests/
git commit -m "feat(persistence): implement 0014 atomic ledger, raw 5-class CAS, and replaySessionKey isolation"
```

---

### Task 4: `#303` Corrupt `.m1` Dual-Slot Preservation, Same-SHA Repair & Lease Verification

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Persistence/CacheManifestDAO.swift:12-33,223-265,284-305`
- Modify: `ios/Contracts/Sources/KlineTrainerPersistence/Internal/CacheManifestDAOImpl.swift:114-168,332-368`
- Modify: `ios/Contracts/Sources/KlineTrainerPersistence/Internal/CacheManifestDAOImpl+Lifecycle.swift:129-211`
- Modify: `ios/Contracts/Sources/KlineTrainerPersistence/DefaultAppDB+CacheManifest.swift:37-180`
- Modify: `ios/Contracts/Sources/KlineTrainerPersistence/DefaultFileSystemCacheManager+Lease.swift:71-85,173-193,288-337`
- Modify: `ios/Contracts/Sources/KlineTrainerPersistence/DefaultFileSystemCacheManager+Publish.swift:301-366`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/PendingSlotCleaner.swift:43-120,213-283`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/PreviewFakes/InMemoryFakes.swift:734-759,1109-1141,1350-1400`
- Test:
  - Create: `ios/Contracts/Tests/KlineTrainerPersistenceTests/CacheCorruptM1PreservationAndRepairTests.swift`

**Interfaces:**
- Consumes: `PendingTrainingRepository`, `PendingReplayRepository`, `PendingSlotCASToken` (Task 3), `CacheManifestDAO`, `CacheSHA256`
- Produces:
  - `CachePendingSlotOwner.replay(recordId: Int64, startedAt: Int64, replaySessionKey: String? = nil)`
  - `CacheManifestDAO.retireCorruptOrMissingBoundObjectForRepair(logicalFilename: String, schemaVersion: Int, expectedSha256: String, activeReaderSha256s: Set<String>) throws -> String?` (or `repairCorruptOrMissingBoundObject` inside single `dbQueue.write` transaction updating `cache_objects` + `cache_bindings.is_installed` without touching `pending_*` or sidecars)
  - `DefaultFileSystemCacheManager`: `.m1` (`schemaVersion == 3`) corrupt/0-byte/missing eviction sets `is_installed = 0, has_local_owner = 0` keeping `binding_state = 'bound'`, `bound_sha256`, `training_set_id`, and both `pending_*` slots + sidecars; narrow same-SHA redownload repair branch in `publishCore`

**Staged Checkpoint & Failure Exit:** After Task 4, `#303` corrupt `.m1` dual-slot preservation, `.healthyWrongDigest` refusal, `activeReaderCounts > 0` blocking, same-SHA repair, `replaySessionKey` owner verification, and v2 `.m3` unchanged eviction pass under both standard Host/XcodeHost and TSan (`-sanitize=thread` / native `-enableThreadSanitizer YES`). Fix any in-scope `#303` concurrency/eviction regressions before committing; escalate only on material spec conflicts.

- [ ] **Step 1: Write failing tests for corrupt `.m1` dual-slot preservation, same-SHA repair, and `replaySessionKey` lease verification**

Write tests covering:
```swift
// CacheCorruptM1PreservationAndRepairTests.swift
@Test("双槽同引损坏/0字节/缺失 v3 .m1 时恢复其一保留 pending_training + pending_replay + 双方 sidecar，降级 is_installed=0 但保留 bound_sha256 并从 listFreshEligibleBindings 剔除")
func corruptM1_preservesDualSlotsAndSidecars_demotesInstallOnly() async throws

@Test("健康但摘要不匹配 (.healthyWrongDigest) 与 activeReaderCounts > 0 严禁重绑或覆盖本地文件")
func healthyWrongDigestAndActiveReader_failClosedWithoutOverwrite() async throws

@Test("受保护损坏 v3 槽位通过同 SHA 合法重下后无缝恢复，且错 SHA 重下被拒；通过 Raw CAS 精确清单槽保留另一槽")
func sameShaRedownloadRepairsProtectedM1Slot_andRawCASClearsSingleSlot() async throws

@Test("replaySessionKey 全链路 owner 校验：非空 key 与 nil/旧 key/同秒不同 key 严格隔离")
func verifyPendingSlotOwner_enforcesReplaySessionKeyParity() async throws

@Test("v2 .m3 真损坏仍按 #303 原逻辑自动清理并退护")
func corruptV2M3_preservesOriginalEvictionBehavior() async throws
```

- [ ] **Step 2: Run tests to verify failure (Red)**

Run: `swift test --package-path ios/Contracts --filter "CacheCorruptM1PreservationAndRepairTests"` (or native scoped `-only-testing:KlineTrainerPersistenceTests/CacheCorruptM1PreservationAndRepairTests` with `$PINNED_PACKAGES` per Test Runner Note).
Expected: FAIL (`replaySessionKey` parameter missing on `CachePendingSlotOwner.replay`, corrupt `.m1` still deletes `pending_*` slots, same-SHA repair blocked by `retireCorruptOrMissingObject`).

- [ ] **Step 3: Implement Task 4 `#303` preservation, same-SHA repair, and `replaySessionKey` lease verification**

1. Update `CacheManifestDAO.swift`:
   - Extend `CachePendingSlotOwner.replay(recordId: Int64, startedAt: Int64, replaySessionKey: String? = nil)` (default `nil` preserves existing callers).
   - Add `repairCorruptOrMissingBoundObject(...)` / `commitSameShaRepair(...)` on `CacheManifestDAO` (and `CacheManifestDAOImpl`).
2. Update `CacheManifestDAOImpl.swift` & `CacheManifestDAOImpl+Lifecycle.swift`:
   - `verifyPendingSlotOwner`: for `.replay(let recordId, let startedAt, let replaySessionKey)`, query `replay_session_key` from `pending_replay WHERE id = 1` and enforce strict parity (`non-nil` trimmed non-empty key must equal `row.replay_session_key`; `nil` key must match `row.replay_session_key == nil`).
   - `evictCorruptBoundSlot`: when `schemaVersion == 3`, do NOT delete `pending_training`, `pending_replay`, or sidecars; require `!activeReaderSha256s.contains(boundSha)` and `!preEvictProtection.isUnknown`; set `cache_bindings SET is_installed = 0, has_local_owner = 0` keeping `binding_state = 'bound'` and `bound_sha256`; return `[]` if protected by pending slots (only unlink physical object if truly unreferenced & not protected). Preserve existing deletion behavior when `schemaVersion == 2`.
3. Update `DefaultFileSystemCacheManager+Lease.swift` & `PendingSlotCleaner.swift`:
   - In `PendingSlotCleaner`: when `schemaVersion == 3`, never call `clearMatchingSlots` / `clearMatchingSlotsAndDeleteCorruptFile` to wipe `pending_*` on corrupt/missing `.m1`; call `leaseCache.evictCorruptBoundSlot(...)` only to demote `is_installed` (while preserving slots) and rethrow the error so callers enter diagnostic/recoverable UI.
   - In `DefaultFileSystemCacheManager+Lease.swift`: when `fileURL` does not exist on disk during `evictConfirmedCorruptBoundSlotLocked` for `schemaVersion == 3`, treat missing disk file as confirmed missing/corrupt for demoting `is_installed = 0, has_local_owner = 0` (if `activeReaderCounts[boundSha, default: 0] == 0`) while keeping `bound_sha256` & `pending_*` slots intact.
4. Update `DefaultFileSystemCacheManager+Publish.swift`:
   - In `resolveAndStagePhysicalObjectLocked` / `publishCore`: when `existingObj` is missing/zero-byte/corrupt on disk (`verifyObjectOnDiskLocked == false`, NEVER `.healthyWrongDigest`) and `retireCorruptOrMissingObject` returns `false` solely because `pending_*` protects that bound SHA, enter the narrow same-SHA repair path:
     - Verify staging file already passed `openAndVerify(expectedSchemaVersion: 3)` and `prepared.sha256 == existingObj.contentSha256` (and matches `existingBinding.boundSha256`);
     - Inside `queue`, confirm `activeReaderCounts[prepared.sha256, default: 0] == 0`;
     - Reverify existing target on disk is missing or confirmed corrupt/0-byte (fail-closed on `.healthyWrongDigest` or unknown I/O);
     - Atomically place verified `.staging` at `objects/<sha256>.sqlite` (reusing if healthy canonical target already exists) and commit single `dbQueue.write` transaction updating `cache_objects` & restoring `cache_bindings.is_installed` (honoring `#303` source ownership & capacity without touching `pending_*` or sidecars).
5. Update `InMemoryFakes.swift` (`RepositoryBackedPendingSlotVerifier`, `InMemoryCacheManager`) to mirror `replaySessionKey` verification, `.m1` slot preservation, and same-SHA repair.

- [ ] **Step 4: Run tests (including TSan) to verify pass (Green)**

Run (Host + TSan, with native `-enableThreadSanitizer YES` fallback when nested SwiftPM blocks `swift test`):
```bash
swift test --package-path ios/Contracts --filter "CacheCorruptM1PreservationAndRepairTests|CacheReadLeaseConcurrencyTests|CachePublicationAndCrashTests|CacheLegacyAdoptionTests"
swift test --package-path ios/Contracts --sanitize=thread --filter "CacheCorruptM1PreservationAndRepairTests|CacheReadLeaseConcurrencyTests"

# Native XcodeHost TSan fallback (with prepared $PINNED_PACKAGES):
RUN_ID="wp-a10-vl-t4-$(date +%Y%m%d-%H%M%S)-$$"
(cd ios/Contracts && set -o pipefail && xcodebuild test \
  -scheme KlineTrainerContracts-Package \
  -destination 'platform=macOS' \
  -enableThreadSanitizer YES \
  -only-testing:KlineTrainerPersistenceTests/CacheCorruptM1PreservationAndRepairTests \
  -only-testing:KlineTrainerPersistenceTests/CacheReadLeaseConcurrencyTests \
  -clonedSourcePackagesDirPath "$PINNED_PACKAGES" \
  -disableAutomaticPackageResolution -skipPackageUpdates \
  -derivedDataPath "/tmp/tsan-derived-$RUN_ID" \
  -resultBundlePath "/tmp/tsan-$RUN_ID.xcresult")
```
Expected: PASS (0 failures, 0 TSan data races, 0 `Sources/` warnings).

- [ ] **Step 5: Commit Task 4**

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/Persistence/CacheManifestDAO.swift \
  ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/PendingSlotCleaner.swift \
  ios/Contracts/Sources/KlineTrainerContracts/PreviewFakes/InMemoryFakes.swift \
  ios/Contracts/Sources/KlineTrainerPersistence/ \
  ios/Contracts/Tests/KlineTrainerPersistenceTests/CacheCorruptM1PreservationAndRepairTests.swift
git commit -m "feat(cache): preserve corrupt m1 dual slots, add same-SHA repair, and bind replaySessionKey"
```

---

### Task 5: `TrainingSessionCoordinator` Lifecycle, Pre-0014 v3 Convergence, Replay & UI Truthfulness

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator+Epochs.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator+Replay.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator+Review.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/App/AppRouter.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/App/AppRouter+Epochs.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/App/AppRootView.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/HomeContent.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/HomeView.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/HomeSparkline.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/AnalyticsCareerEngine.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/AnalyticsFormatting.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/EpochArchiveContent.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/SettlementContent.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingTopBarContent.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/HistoryActionContent.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/HistoryActionSheet.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingView.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingView+Teardown.swift`
- Modify (`#if DEBUG` synthetic runtime scenarios ONLY, zero Release code & zero real user/market data):
  - `ios/Contracts/Sources/KlineTrainerPersistence/DebugFixtures/DebugFixtureData.swift`
  - `ios/Contracts/Sources/KlineTrainerPersistence/DebugFixtures/AppContainer+DebugSeed.swift`
  - `ios/KlineTrainer/KlineTrainer/KlineTrainerApp.swift` (pass optional `#if DEBUG` synthetic ledger scenario env flag, preserving default `KLINE_SEED_FIXTURE=1` `.m3` contract)
- Test:
  - Create: `ios/Contracts/Tests/KlineTrainerPersistenceTests/CoordinatorVersionedLifecycleTests.swift`
  - Create: `ios/Contracts/Tests/KlineTrainerPersistenceTests/CoordinatorPre0014UpgradeTests.swift`
  - Create: `ios/Contracts/Tests/KlineTrainerContractsTests/UI/HomeCorruptPendingRecoveryTests.swift`
  - Create: `ios/Contracts/Tests/KlineTrainerContractsTests/UI/SettlementAndUITruthfulnessTests.swift`
  - Modify (align non-finite `"—"` assertions per Spec §3.2(3)):
    - `ios/Contracts/Tests/KlineTrainerContractsTests/UI/SettlementContentTests.swift:187-205`
    - `ios/Contracts/Tests/KlineTrainerContractsTests/UI/HomeContentTests.swift:342-355`

**Interfaces:**
- Consumes: `LedgerKernel`, `SettlementRequestFingerprint`, `SessionFinalizationPort` (statically inheriting `SessionReceiptReconciliationPort`), `FinalizationReceiptStatus`, `PendingSlotCASToken`, `PendingSlotDiagnosticsPort`, `CacheLeaseProviding`
- Produces:
  - `TrainingSessionCoordinator`: `frozenSettlementRequest`, `autosaveGeneration: UInt64`, `activeReplaySessionKey: String?`, `resolvePendingFinalizeOutcome(for:)` (4-outcome receipt check), `canForceCloseWithNonNegativeCash` / `unableToForceCloseMessage`, `discardCorruptPendingSlot(casToken:)`, `discardCorruptReplaySlot(casToken:)`
  - `HomeContent`: `PendingSlotDisplayState` (`.none`, `.resumable`, `.corrupt(reason: String, casToken: PendingSlotCASToken)`), `anonymousResumeSubtitle` preserved for `.resumable`
  - `AppRouter`: `corruptPendingDiagnostic`, `corruptReplayDiagnostic`, `discardCorruptPendingSlot()`, `discardCorruptReplaySlot()`

**Staged Checkpoint & Failure Exit:** After Task 5, all Coordinator lifecycle, frozen request invalidation, 4-outcome receipt reconciliation, pre-0014 v3 3-way upgrade/mirror/fail-closed, Replay key/fee binding, synthetic `#if DEBUG` fixture provisioning (`#if DEBUG` only, preserving default `DebugFixtureData.schemaVersion == 2`), and UI pure-model + SwiftUI tests pass in Host/XcodeHost and Mac Catalyst. Fix any in-scope test/guard regressions (including preserving `supportedSchemaVersions: SUPPORTED_TRAINING_SET_SCHEMA_VERSIONS` in `TrainingSessionCoordinator.swift`); escalate only if a genuine spec contradiction arises.

- [ ] **Step 1: Write failing tests for Coordinator lifecycle, pre-0014 v3 convergence, and UI truthfulness**

Write tests covering:
```swift
// CoordinatorVersionedLifecycleTests.swift
@Test("全新 .m1 Normal 行为链路：fresh 启动选中 .v3Versioned -> saveProgress 写入 writerVersion=1 -> resumePending -> 精确入账；.m3 保持 .v2Legacy")
func freshNormalM1_wiresV3ModePersistWriter1AndExactFinalize() async throws

@Test("全新 .m1 Replay(源 writerVersion==nil 迁移前合法 raw 费率 & writerVersion==1 两种源)：均选 .v3Versioned -> 源记录 writer_version 不变 -> saveReplayProgress 写入 writerVersion=1 与 row+sidecar 新 replaySessionKey -> resumePendingReplay -> 精确结算；.m3 保持 .v2Legacy")
func freshReplayFromValidRawM1_bothNilAndWriter1SourcesUseV3VersionedAndPersistKey() async throws

@Test("GRDB 持久化负费率 pre-0014 .m1 Replay 历史兜底与干净暂存续局：普通 loadRecordBundle 清洗但 replay(recordId:) 通过 loadRecordBundleRawFees 见原始 -0.001 -> 选 .m1HistoricalRead(源有效费率 0.0, writerVersion==nil) -> saveReplayProgress 存干净 0.0 与 nil -> resumePendingReplay 校验同源有效费率后以源有效费率重建引擎继续；原源行不变；v1 畸形源拒收；.m3 保持 legacy")
func freshReplayAndCleanSaveResume_fromPre0014NegativeFeeM1_retainsM1HistoricalReadWithoutMisPromotingToWriter1() async throws

@Test("GRDB Replay 续局暂存费率污损(负费率 zero-op)与有效费率/minCommissionEnabled 失配拦截(分别覆及合法原始源与可清洗负费率源)：零清洗、零隐式清理、走 Path C 原样保留 SQLite 行与 sidecar 且不构建引擎；InMemory 对等")
func resumePendingReplay_dirtyZeroOpAndValidOrMinFlagMismatchPending_preserveExactRawSlotAndSidecarWithoutEngine() async throws

@Test("autosave 生命周期：requestAutosave->saveProgress 不自等待；后台 flushAutosave 不置 terminating；back/exitPreservingProgress 3段预检+写后回读核验")
func autosave_noSelfWaitAndThreePhaseSaveReadbackVerification() async throws

@Test("冻结请求与 4 态静态收据核验(真 DefaultAppDB / InMemorySessionFinalizationPort / StubFinalization)：(1) 真预提交失败(.absent, 零写入)->改画线/推进非终局空仓->重试生成新 createdAt/digest，未变更重试复用；(2) 已提交模糊(.matched)->刷新当前余额(含 0.0)不重插不重开；(3) 同 key 失配(.mismatched)->保持 finalizeFailed/terminating/frozen，绝不走 handleSessionEnded；(4) 注入核对查询异常(failNextReconcile)->保持 blocked/terminating/frozen，绝不重开或自动重交")
func finalize_frozenRequestInvalidationAndFourOutcomeReceipt() async throws

@Test("Replay 强绑源 record.feeSnapshot 与 totalCapital；replaySessionKey 同秒隔离；Review 端上无容差严格校验")
func replayAndReview_strictSourceBindingAndKeyIsolation() async throws
```
```swift
// CoordinatorPre0014UpgradeTests.swift
@Test("迁移前 writerVersion==nil v3 Normal 与 Replay 三路径收敛：Path A CAS 原子升级 Normal(跳过 2e20 mark/old dd==0 -> v3) 与 Replay(新 replaySessionKey + owner sidecar + 源 fee/totalCapital 校验)；源失配/损坏 Replay 拒绝升级且零改写；Path B 容差漂移离线镜像；Path C 损坏保槽进 unresumable")
func pre0014V3_normalAndReplay_threeWayConvergence() async throws
```
```swift
// HomeCorruptPendingRecoveryTests.swift & SettlementAndUITruthfulnessTests.swift
@Test("HomeContent/HomeView/HistoryActionSheet 区分可续(anonymousResumeSubtitle 盲测脱敏) vs 损坏旧槽(原因 + Raw CAS 显式放弃，禁静默开新局)")
func homeAndHistory_corruptSlotNeverSilentFreshStart()

@Test("无法强平结算(100 @ 0.01 余 2)展示提示卡、保留持仓现金、提供打开复盘查看与显式放弃本局(不动用周期余额)")
func unableToForceClose_showsTruthfulCardAndPreservesEpochBalance() async

@Test("非有限/溢出收益率显示 '—' 而非 'inf%' 或 '0.00%'；EpochArchive/HomeSparkline/AnalyticsCareerEngine 按 id ASC 折叠 1e20->99.95 且无虚假断层")
func uiFormattingAndCausalFolding_exactClosingCashAndOverflowDash()
```

- [ ] **Step 2: Run tests to verify failure (Red)**

Run: `swift test --package-path ios/Contracts --filter "CoordinatorVersionedLifecycleTests|CoordinatorPre0014UpgradeTests|HomeCorruptPendingRecoveryTests|SettlementAndUITruthfulnessTests"` (or native scoped `-only-testing` with `$PINNED_PACKAGES` per Test Runner Note).
Expected: FAIL.

- [ ] **Step 3: Implement Coordinator lifecycle, pre-0014 v3 convergence, and UI truthfulness**

1. `TrainingSessionCoordinator.swift` & `+Epochs.swift` & `+Replay.swift` & `+Review.swift`:
   - Add `autosaveGeneration: UInt64` (incremented on session start, resume, and `endSession()`), `activeReplaySessionKey: String?`, and `frozenSettlementRequest: FrozenSettlementRequest?` (holding canonical terminal snapshot excluding `createdAt`, plus frozen `createdAt`, `record`, `ops`, `originalDrawings`, `sessionKey`).
   - **Pin explicit `ledgerMode` across ALL 5 `TrainingEngine.make` call sites & propagate writer/key fields on BOTH save paths**:
     - `makeAndActivateNormalEngine` (`+Epochs.swift:104-142`): pass `ledgerMode: LedgerKernel.mode(forSchemaVersion: loaded.file.schemaVersion, writerVersion: loaded.file.schemaVersion == 3 ? LedgerWriterVersion.v1ExactCash : nil)` so fresh `.m1` always runs `.v3Versioned` and `.m3` runs `.v2Legacy`.
     - `resumePending()` -> `makeResumedNormalEngine` (`Coordinator.swift:164-190`, `+Epochs.swift:186-222`): run §4.2 pre-0014 `pending_training` convergence FIRST (`loadPending()` decodes `schemaVersion == 3` RAW and throws `.dbCorrupted` on dirty fees without clearing); pass `.v3Versioned` iff `schemaVersion == 3 && writerVersion == 1` (existing or Path A `upgradePre0014V3PendingAtomically`), `.m1HistoricalRead` iff Path B offline mirror passes, `.v2Legacy` for `.m3`; preserve `.m1` corrupt slot fail-closed on Path C (NEVER silent auto-`clearPending` on `schemaVersion == 3`) without constructing an engine.
     - **Source-Derived Replay Effective Fee Helper (`resolveReplaySourceEffectiveFee`)**: compute effective fee **ONCE** from raw `recordRepo.loadRecordBundleRawFees(id:)` (never modified source row):
       - `schemaVersion == 3 && rawFeeValid` (`commissionRate.isFinite && commissionRate >= 0.0`, whether `record.writerVersion` is `nil` or `1`, with `totalCapital > 0` finite, `0 <= startTick <= finalTick <= maxTick`, and `resolvedClosingCash()` if `writerVersion == 1`) -> **`sourceEffectiveFee = record.feeSnapshot` (exact raw)**, eligible for `.v3Versioned` (fresh Replay & Path A);
       - `schemaVersion == 3 && record.writerVersion == nil && !rawFeeValid` (decodable historical `nil` source legitimately requiring legacy corruption cleaning under `sanitizedForLegacyCorruption()`, structural `totalCapital`/`finalTick` valid) -> **`sourceEffectiveFee = record.feeSnapshot.sanitizedForLegacyCorruption()` (sanctioned sanitized SOURCE fee ONLY)**, `.m1HistoricalRead` (`writerVersion = nil`, `activeReplaySessionKey = nil`);
       - `schemaVersion == 3 && (record.writerVersion == 1 && !rawFeeValid)` or unknown `writerVersion` / undecodable JSON / invalid `totalCapital` or `finalTick` -> **fail-closed `.dbCorrupted` / `invalidPlayableBounds`** (strict `v1` invalid/raw unreadable NEVER sanitized or promoted);
       - `schemaVersion == 2` (`.m3`) -> `sourceEffectiveFee = record.feeSnapshot.sanitizedForLegacyCorruption()`, `.v2Legacy` (`writerVersion = nil`, `activeReplaySessionKey = nil`).
     - `replay(recordId:)` -> `makeAndActivateFreshReplay` (`+Replay.swift:46-55,179-221`): load source via `recordRepo.loadRecordBundleRawFees(id: recordId)` and apply `resolveReplaySourceEffectiveFee` -> fresh `.m1` valid raw (`nil` or `1` source) starts `.v3Versioned` + new `activeReplaySessionKey = makeSessionKey()` (`writerVersion = 1` on save); cleanable dirty historical `nil` `.m1` starts `.m1HistoricalRead` with verified `sourceEffectiveFee` (`writerVersion = nil`, `activeReplaySessionKey = nil`, `#303` owner `.replay(recordId:startedAt:replaySessionKey: nil)`); `.m3` starts `.v2Legacy`; source `training_records` row untouched in all branches.
     - `resumePendingReplay(recordId:)` -> `loadVerifiedReplayTarget` + `loadReplaySlotForResume` + `makeAndActivateResumedReplay` / `makeResumedReplayEngine` (`+Replay.swift:60-79,144-170,223-284`):
       - **Zero hidden wipe on `schemaVersion == 3`**: when `loadReplay()` / `decodePosition` throws `.dbCorrupted` (including raw negative/non-finite `pending_replay.fee_snapshot`!), inspect `inspectPendingReplayDiagnostic()` FIRST: if `schemaVersion == 3`, do **NOT** call `clearReplay()` — route straight to **Path C** preserving exact original SQLite row & `ReplayEnvelope` sidecar with `Raw CAS` diagnostic (keep auto-`clearReplay()` ONLY for `schemaVersion == 2` legacy self-healing);
       - Load raw source via `recordRepo.loadRecordBundleRawFees(id: pending.recordId)`, verify `trainingSetFilename`/`trainingSetSchemaVersion`, and obtain `sourceEffectiveFee` via `resolveReplaySourceEffectiveFee` once;
       - **Universal Full `FeeSnapshot` Source-Binding Guard (before Path A, Path B, or `TrainingEngine.make`)**: for ALL `.m1` (`schemaVersion == 3`) resumes (`writerVersion == nil` OR `1`), require decoded raw `pending.feeSnapshot` finite `>= 0` (already un-sanitized by `loadReplay`) AND **exact full `FeeSnapshot` equality `pending.feeSnapshot == sourceEffectiveFee`** (comparing BOTH `commissionRate` AND `minCommissionEnabled`!). Any differing rate or `minCommissionEnabled` mismatch (under either valid or cleanable dirty source) immediately routes to **Path C** (preserving exact original SQLite row & sidecar unchanged, ZERO hidden auto-discard, ZERO mutation, ZERO engine constructed);
       - After equality holds:
         - `pending.writerVersion == 1`: require `.v3Eligible`, non-empty `pending.replaySessionKey`, matching `ReplayEnvelope.replaySessionKey`, exact opening `exactOpeningCapitalMatches`, and full `LedgerKernel` replay -> resume `.v3Versioned` passing **`fees: sourceEffectiveFee`**;
         - `pending.writerVersion == nil`: attempt **Path A** ONLY when `sourceEffectiveFee` was raw-valid (`.v3Eligible`) AND all strict Path A proofs pass (`upgradePre0014V3ReplayAtomically` minting `newReplaySessionKey` + atomic-tick drawdown -> `.v3Versioned` with **`fees: sourceEffectiveFee`**); otherwise allow **Path B** (`.m1HistoricalRead`, `writerVersion = nil`, `activeReplaySessionKey = nil`, source unchanged) when `sourceEffectiveFee` matches equal clean `pending.feeSnapshot` (from cleanable historical `nil` source or tolerance-drift legacy `.m1` passing B3 mirror + zero-cash-loss gate) AND all existing legacy arithmetic/fee/position/bounds proofs (`isReplaySnapshotValid`, `hasValidReplayBalances`, decoded `PositionManager`, `0 <= startTick <= globalTickIndex <= maxTick`) hold — zero false barrier against authorized historical Replay; any proof failure -> **Path C** preserving exact SQLite row & sidecar;
         - `pending.trainingSetSchemaVersion == 2`: existing `.v2Legacy` (`activeReplaySessionKey = nil`, `writerVersion = nil`);
       - **`makeResumedReplayEngine`**: pass the verified **`fees: sourceEffectiveFee`** (and `ledgerMode`) directly to `TrainingEngine.make(.replay(fees: sourceEffectiveFee, maxTick: loaded.maxTick), ...)`, NEVER constructing an engine from unverified `pending.feeSnapshot`.
     - `review(recordId:)` / `resumePendingReview(recordId:)` -> `makeAndVerifyReviewEngine` / `verifyReviewLedgerEndpoint` (`+Review.swift:117-154,393-484`): pass `ledgerMode: LedgerKernel.mode(forSchemaVersion: target.record.trainingSetSchemaVersion, writerVersion: target.record.writerVersion)` (so historical `.m1` with `writerVersion == nil` uses `.m1HistoricalRead`) and verify via `LedgerKernel` (`Record.resolvedClosingCash()`), preserving `.v2Legacy` tolerance.
     - `saveProgress(engine:)` (`Coordinator.swift:193-222`): populate `PendingTraining.writerVersion = (engine.ledgerMode == .v3Versioned ? LedgerWriterVersion.v1ExactCash : nil)`.
     - `saveReplayProgress(engine:)` (`+Replay.swift:81-109`): populate `PendingReplay.writerVersion = (engine.ledgerMode == .v3Versioned ? LedgerWriterVersion.v1ExactCash : nil)` (`nil` for `.m1HistoricalRead` / `.v2Legacy`), `PendingReplay.replaySessionKey = (engine.ledgerMode == .v3Versioned ? activeReplaySessionKey : nil)`, and `ReplayEnvelope` sidecar matching `replaySessionKey` (preserving `engine.fees` & `engine.initialCapital`).
   - Enforce `fenceAndDrainAutosaves()` ONLY at external lifecycle boundaries (`finalize`, `replaySettlementPayload`, `discardSession`, `back()`, `exitPreservingProgress()`, `endSession()`). Ensure `saveProgress`, `saveReplayProgress`, `performAutosaveIteration`, and `flushAutosave` NEVER call `fenceAndDrainAutosaves()`, NEVER await `autosaveTask?.value` from inside `autosaveTask`, and NEVER set `terminating = true`.
   - In `finalize(engine:)`: run K-line bounds & `LedgerKernel.evaluateSettlement(..., feeSnapshot: engine.fees)` pre-flight OUTSIDE DB lock before calling `finalization.finalizeSession(...)`. On `finalize` failure/cancellation when `endSession()` hasn't run: call `try finalization.reconcileFinalizationReceipt(record: frozen.record, ops: frozen.ops, drawings: frozen.originalDrawings, sessionKey: frozen.sessionKey)` directly on `finalization: SessionFinalizationPort` (statically required; ZERO optional cast `as?` and ZERO default `.absent`/`.matched` extension!): `.absent` -> restore `terminating = false`, keep pending, invalidate `frozenSettlementRequest` on any subsequent mutation; `.matched(id, closingCash, authoritativeBalance)` -> update `settings.refreshTotalCapital(authoritativeBalance)` without reopening edits; `.mismatched` -> stay `finalizeFailed`, keep `terminating = true` & `frozenSettlementRequest`, forbid edits/autosave/auto-resubmit; thrown error (`readFailure`) -> keep `terminating = true` & `frozenSettlementRequest` (never reopen edits or auto-resubmit).
   - On non-DB lifecycle failure (`replaySettlementPayload`, `back()`, `exitPreservingProgress()`, `discardSession()`) when `autosaveGeneration` unchanged: restore `terminating = false`; use `clearReplay(ifReplaySessionKey:)` when `activeReplaySessionKey != nil`.
   - Implement 3-phase `saveProgress` / `saveReplayProgress` / `pendingCheckpointStatus`: precheck pure values -> persist (incl. `writerVersion` & `replaySessionKey`) -> read back committed DB state + verify `#303` cache + `startTick <= globalTickIndex <= maxTick` + `LedgerKernel` deterministic replay before returning `.usable` or reporting saved.
   - Keep `supportedSchemaVersions: SUPPORTED_TRAINING_SET_SCHEMA_VERSIONS` reference in `TrainingSessionCoordinator.swift`.
2. UI & Presentation Models:
   - `HomeSparkline.build`, `AnalyticsCareerEngine` (`validCapitalRecords`, `computeDiscontinuitySequences`, `resolveCapitalTotals`, `buildCapitalCurve`), `EpochArchiveContent.computeEpochMetrics`, `SettlementContent.resolvedCapitalValue`, `EpochArchiveContent.makeSessionRow`, `HomeContent.makeRow`: use `record.resolvedClosingCash()`; fold causal sequences by `id ASC` while keeping UI lists `(createdAt DESC, id DESC)`.
   - `SettlementContent`, `EpochArchiveContent`, `HomeContent`, `AnalyticsFormatting`, `TrainingTopBarContent`, `HistoryActionContent`: render `"—"` when `!value.isFinite` or `!(abs(rate) * 100.0).isFinite`. Update `SettlementContentTests` (`nonFiniteInputsHandledSafely`) & `HomeContentTests` (`nanInit`, `infCap`) to assert `"—"`.
   - `AppRouter+Epochs.swift` / `AppRouter.swift` / `HomeView.swift` / `HistoryActionSheet.swift`: surface `PendingTrainingDiagnostic` / `PendingReplayDiagnostic` so corrupt/unresumable slots NEVER silently fall back to `"开始训练"`, instead displaying the diagnostic reason + explicit `Raw CAS` discard action (preserving `anonymousResumeSubtitle` & `DisplayTextSanitizer` for healthy resumes).
   - `TrainingView.swift` & `TrainingView+Teardown.swift`: when `forceCloseManually()` fails with `engine.lastForceCloseFailure == .negativeCashOnForceClose`, present `"无法完成强平结算（卖出费用超过当前可用资金）"` card preserving live position/cash, offering `"打开复盘查看"` (read-only view of current session without mutating epoch balance) and `"显式放弃本局（不动用周期余额）"` (`discard` without touching epoch balance).
3. Minimal Synthetic `#if DEBUG` Simulator Runtime Fixture Hook (note existing `KLINE_SEED_FIXTURE=1` in `DebugFixtureData.swift:36` only seeds `schemaVersion == 2` `.m3` with `writerVersion == nil` and healthy `pending_training`):
   - Keep default `KLINE_SEED_FIXTURE=1` `.m3` seed untouched so `AppContainerDebugSeedTests` and all prior acceptance checklists remain green.
   - Add an opt-in `#if DEBUG`-only synthetic scenario selector (e.g. `KLINE_SEED_FIXTURE=1` + `KLINE_LEDGER_SCENARIO` handled inside `AppContainer+DebugSeed.swift` / `DebugFixtureData.swift` and forwarded from `KlineTrainerApp.swift` strictly under `#if DEBUG`) producing purely synthetic `.m1` (`schemaVersion == 3`) scenarios with zero real user/market data:
     - `v1HealthyResume`: `.m1` `writerVersion = 1` settled session + healthy resumable `.m1` `pending_training` (verifies `anonymousResumeSubtitle` blind privacy);
     - `v1CorruptDualSlots`: `.m1` corrupt `pending_training` + resumable/corrupt `pending_replay` (verifies `HomeView` / `HistoryActionSheet` diagnostic reason + explicit `Raw CAS` discard);
     - `v1UnableToForceClose`: deterministic synthetic `.m1` session pre-positioned at `cash = 2.0`, `100 shares @ 0.01` at penultimate/terminal boundary (verifies `"无法完成强平结算（卖出费用超过当前可用资金）"`, `"打开复盘查看"`, `"显式放弃本局（不动用周期余额）"`, and `"—"` non-finite formatting).

- [ ] **Step 4: Run tests to verify pass (Green)**

Run: `swift test --package-path ios/Contracts --filter "CoordinatorVersionedLifecycleTests|CoordinatorPre0014UpgradeTests|HomeCorruptPendingRecoveryTests|SettlementAndUITruthfulnessTests|SettlementContentTests|HomeContentTests|EpochArchiveContentTests|HomeSparklineTests|AnalyticsEpochCareerTests|TrainingTopBarContentTests"` (or native scoped `-only-testing` with `$PINNED_PACKAGES` per Test Runner Note).
Expected: PASS (0 failures, 0 `Sources/` warnings).

- [ ] **Step 5: Commit Task 5**

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/ \
  ios/Contracts/Sources/KlineTrainerContracts/App/ \
  ios/Contracts/Sources/KlineTrainerContracts/UI/ \
  ios/Contracts/Sources/KlineTrainerPersistence/DebugFixtures/ \
  ios/KlineTrainer/KlineTrainer/KlineTrainerApp.swift \
  ios/Contracts/Tests/
git commit -m "feat(coordinator,ui): add frozen settlement reconciliation, pre-0014 upgrade, and truthful recovery UI"
```

---

### Task 6: Backend B3/B4 Parity, OpenAPI `1.10`, & Cross-End M0.1 `1.26` Alignment

**Files:**
- Modify: `backend/qmt_pilot_db.py:25`
- Modify: `backend/app/main.py:168`
- Modify: `backend/app/sync_settled_models.py:236-267,500-547,589-776`
- Modify: `backend/app/sync_settled_repo.py:307-323`
- Modify: `backend/app/sync_state_models.py:280-342`
- Modify: `backend/app/sync_state_retypers.py:109-185`
- Modify: `backend/openapi.yaml:4,6,2295-2390,3112-3270`
- Modify: `backend/DEPLOY_CLOUD.md` (append `WP-A10-VersionedLedger` compatibility note referencing `CONTRACT_VERSION = "1.26"` and `OpenAPI = "1.10"` with `PG 0011 / P6b 332` unchanged)
- Modify: `docs/runbooks/2026-08-24-qmt-nas-deployment.md` (same compatibility note)
- Modify:
  - `backend/tests/test_frozen_contract_texts.py:40,311,317-318,433-446,496,549`
  - `backend/tests/test_openapi.py:31,380+`
  - `backend/tests/test_health.py:83`
  - `backend/tests/test_api_routes_hardening.py:951`
  - `backend/tests/test_qmt_pilot_db.py:147,658-661`
  - `backend/tests/test_publish_bundle.py:277`
  - `backend/tests/test_sync_state_models.py:167`
  - `backend/tests/fixtures/sync_settled_v1.json:2`
  - `backend/tests/fixtures/sync_state_v1.json:2`
- Test:
  - Modify/Expand: `backend/tests/test_sync_settled.py` (includes B3 models, `verify_record_and_fold`, Review endpoint, and HTTP POST/GET routes)
  - Modify/Expand: `backend/tests/test_sync_state_models.py`
  - Modify/Expand: `backend/tests/test_sync_state_routes.py` (B4 PUT/GET routes preserving explicit `null` fields while omitting `None` `writerVersion` / `replaySessionKey`)
  - Modify/Expand: `backend/tests/test_openapi.py`

**Interfaces:**
- Consumes: Swift `CONTRACT_VERSION = "1.26"`, `LedgerWriterVersion.v1ExactCash = 1`, `LedgerKernel` left-associative arithmetic
- Produces:
  - `RecordPayload`: `closingCash: FiniteFloat | None = Field(default=None, ge=0.0)`, `writerVersion: StrictInt | None = Field(default=None)` with selective omission when `writerVersion is None`
  - `verify_record_and_fold` / `_verify_swift_review_endpoint`: exact `writerVersion == 1` branch (no K-line dependency; `0 <= op.globalTick <= record.finalTick`; terminal `maxDrawdown` domain; `0` ops valid; exact `closingCash` return)
  - `_PendingBasePayload`: `writerVersion: StrictInt | None = Field(default=None)`
  - `PendingReplayPayload`: `replaySessionKey: StrictStr | None = Field(default=None)` (using `pydantic.StrictStr` + `check_clean_string`)
  - OpenAPI `1.10`, `CONTRACT_VERSION = "1.26"`

**Staged Checkpoint & Failure Exit:** After Task 6, `test_frozen_contract_texts.py`, `test_openapi.py`, `test_prod_ops_hardening.py`, `test_sync_settled.py`, `test_sync_state_models.py`, and local `backend pytest` pass without digest drift on `sync_settled_v1.json` / `sync_state_v1.json` (record any local Linux-only / unavailable Docker-PG skips honestly; strict 0-skipped Ubuntu CI runs after PR creation). Fix any in-scope test failures and re-run; escalate as a blocker ONLY if any legacy fixture SHA-256 changes unexpectedly or `exclude_none=True` threatens explicit `null` keys.

- [ ] **Step 1: Write failing backend tests (Red)**

Add tests to `backend/tests/test_sync_settled.py`, `backend/tests/test_sync_state_models.py`, `backend/tests/test_sync_state_routes.py`, and `backend/tests/test_openapi.py`:
- B3 `RecordPayload` & POST/GET routes (`test_sync_settled.py`): reject `writerVersion` as `True`/`"1"`/`1.0`/`2`, reject half-paired `(closingCash=None, writerVersion=1)` or `(closingCash=100.0, writerVersion=None)`, reject `writerVersion=1` with `trainingSetSchemaVersion != 3` (`422`).
- B3 selective omission: `writerVersion=None` omits `"closingCash"` and `"writerVersion"` from `record_payload_to_canonical_dict`, `retype_record_payload_from_jsonb`, and HTTP JSONResponse (`res.model_dump()`) while preserving all existing explicit `null` fields and keeping `sync_settled_v1.json` SHA-256 digests byte-identical.
- B3 `verify_record_and_fold` + `_verify_swift_review_endpoint` with `writerVersion=1`: passes `1e20 -> 99.95` (and `19990.0`), `0` ops (`maxDrawdown == 0.0`), negative-proceeds valid sell (`cash + proceeds >= 0.0`), rejects `100000.nextDown` opening drift (`409`), rejects `op.globalTick > record.finalTick` (`422`), maintains K-line-free bounds.
- B4 `_PendingBasePayload` & `PendingReplayPayload` (`test_sync_state_models.py` + PUT/GET routes in `test_sync_state_routes.py`): reject `writerVersion` non-`StrictInt` (`True`/`"1"`/`1.0`) and `writerVersion=1` with `schemaVersion != 3`, reject `replaySessionKey` non-`StrictStr` (`123`) or whitespace/missing when `writerVersion=1`; prove B4 PUT/GET HTTP serialization omits ONLY `None` `writerVersion` / `replaySessionKey` on old payloads while preserving existing explicit `null` fields, preserving `sync_state_v1.json` digests.
- OpenAPI `1.10` schema validation via `OAS30Validator`.

- [ ] **Step 2: Run backend tests to verify failure (Red)**

Run: `(cd backend && python3 -m pytest tests/test_sync_settled.py tests/test_sync_state_models.py tests/test_sync_state_routes.py tests/test_openapi.py tests/test_frozen_contract_texts.py tests/test_prod_ops_hardening.py -q)`
Expected: FAIL.

- [ ] **Step 3: Implement backend B3/B4 extensions, OpenAPI `1.10`, and M0.1 `1.26` sync**

1. Update `backend/qmt_pilot_db.py` (`CONTRACT_VERSION = "1.26"`) and `backend/app/main.py` (`version="1.10"`).
2. Update `backend/app/sync_settled_models.py`:
   - Add `closingCash: FiniteFloat | None = Field(default=None, ge=0.0)` and `writerVersion: StrictInt | None = Field(default=None)` to `RecordPayload`; validate `writerVersion in (None, 1)`, `(closingCash is None) == (writerVersion is None)`, and `writerVersion == 1 => trainingSetSchemaVersion == 3`.
   - Implement `@model_serializer(mode="wrap")` on `RecordPayload`, plus filtering in `record_payload_to_canonical_dict` and `retype_record_payload_from_jsonb`: pop `"closingCash"` and `"writerVersion"` ONLY when `writerVersion is None` (NEVER global `exclude_none=True`).
   - Update `verify_record_and_fold` and `_verify_swift_review_endpoint`: branch on `record.writerVersion == 1` with exact `normalize_signed_zero` opening equality, exact left-associative `(notional - expected_commission) - expected_stamp`, `0` ops valid (`maxDrawdown == 0.0`), `cash + expected_proceeds >= 0.0`, exact `replayed_cash == swift_cash == record.closingCash`, exact `profit` and `returnRate` finite checks, K-line-free `0 <= op.globalTick <= record.finalTick` + terminal `maxDrawdown in [-1.0, 0.0]`, returning `record.closingCash`; keep `writerVersion is None` legacy branch intact.
3. Update `backend/app/sync_state_models.py` & `backend/app/sync_state_retypers.py`:
   - Add `writerVersion: StrictInt | None = Field(default=None)` to `_PendingBasePayload` (`in (None, 1)`, `v1 => trainingSetSchemaVersion == 3`).
   - Add `replaySessionKey: StrictStr | None = Field(default=None)` to `PendingReplayPayload` (`pydantic.StrictStr` + `check_clean_string`; non-empty required when `writerVersion == 1`).
   - Selectively omit `"writerVersion"` / `"replaySessionKey"` when `None` in `canonical_pending_payload_to_dict` and `retype_pending_payload_from_jsonb`.
4. Update `backend/openapi.yaml` (`version: "1.10"`, `RecordPayload`, `SyncPendingTrainingPayload`, `SyncPendingReplayPayload`), `backend/DEPLOY_CLOUD.md`, `docs/runbooks/2026-08-24-qmt-nas-deployment.md`, and test version constants in `backend/tests/*` (preserving payload objects inside `sync_settled_v1.json` and `sync_state_v1.json`).

- [ ] **Step 4: Run backend tests to verify pass (Green)**

Run:
```bash
(cd backend && python3 -m pytest tests/test_frozen_contract_texts.py tests/test_openapi.py tests/test_prod_ops_hardening.py tests/test_sync_settled.py tests/test_sync_state_models.py tests/test_sync_state_routes.py tests/test_qmt_pilot_db.py tests/test_publish_bundle.py tests/test_health.py tests/test_api_routes_hardening.py -q)
```
Expected: PASS (0 failed, 0 skipped on the targeted suites above).

- [ ] **Step 5: Commit Task 6**

```bash
git add backend/ docs/runbooks/2026-08-24-qmt-nas-deployment.md
git commit -m "feat(backend): add B3/B4 versioned ledger compatibility and align M0.1 1.26 / OpenAPI 1.10"
```

---

### Task 7: End-to-End Verification Gates, Baselines, Simulator Evidence & Quality Closure

**Files:**
- Modify (ONLY when actual verified Mac Catalyst counts or `#if canImport(UIKit)` tests change from live baseline `3158` SwiftTesting / `292` UIKit; preserve prior evidence, thresholds `DELTA=30`, gate protections, and ALL frozen legacy/negative fixtures in `.github/scripts/fixtures/`):
  - `.github/scripts/catalyst-total-baseline.txt`
  - `docs/superpowers/acceptance/2026-09-01-finalize-alert-truthful-exit.md` (sync `跨轮累计 1864→<new_total>` with `.github/scripts/catalyst-total-baseline.txt` so `FinalizeFailureAlertSourceGuardTests.acceptanceDocCountsMatchReality()` stays green)
  - `.github/scripts/catalyst-uikit-baseline.txt` (ONLY regenerate via `python3 .github/scripts/uikit-expected-tests.py > .github/scripts/catalyst-uikit-baseline.txt` if `#if canImport(UIKit)` test names changed)
  - `.github/scripts/fixtures/pass-main-current.log` (semantic redacted current Catalyst log, zero private paths/user data), `.github/scripts/fixtures/all-passed.tests.json` (real trimmed/redacted JSON from `catalyst-result-tests.sh` / `$CAT_XCRESULT`), and `.github/scripts/catalyst-gate.test.sh` (live baseline assertion & count note whenever verified test counts or UIKit test identities change)
- Modify: `PROJECT_STATUS.md` (record actual verified gate counts without fabricating)

**Interfaces:**
- Consumes: All artifacts from Tasks 1–6
- Produces: Complete verified gate evidence (Host/XcodeHost, native TSan, Catalyst strict gate + self-test, Generic iOS App build, Simulator synthetic runtime + Independent Visual Review PASS, Backend local + post-PR Ubuntu CI plan, Schema drift, Incremental Quality/Lint)

**Execution Rule:** Ordinary repairable test/gate failures found during Task 7 are diagnosed and fixed strictly within task scope and re-verified cleanly (preserving real failure/fix evidence). Only escalate as a blocker if a material spec contradiction, frozen baseline conflict, or persistent unresolvable environment blockage occurs.

- [ ] **Step 1: Run Schema Drift, Host/XcodeHost Swift Suites, and Native TSan**

Run from repository root (`PINNED_PACKAGES` points to an existing verified local `SourcePackages` directory or uniquely prepared offline `Package.resolved` checkout matching `GRDB.swift 6.29.3` / `ZIPFoundation 0.9.20`; NEVER pass `--disable-sandbox`):
```bash
RUN_ID="wp-a10-vl-$(date +%Y%m%d-%H%M%S)-$$"
PINNED_PACKAGES="${PINNED_PACKAGES:-/tmp/kline-pinned-packages}"

bash scripts/check_app_schema_drift.sh
swift test --package-path ios/Contracts
swift test --package-path ios/Contracts --sanitize=thread --filter "CacheCorruptM1PreservationAndRepairTests|CacheReadLeaseConcurrencyTests|CoordinatorVersionedLifecycleTests"
```
When nested SwiftPM sandboxing blocks `swift test`, run BOTH native XcodeHost (`platform=macOS`) and native Xcode TSan (`-enableThreadSanitizer YES`) with pinned packages and distinct derived/result bundle paths:
```bash
(cd ios/Contracts && set -o pipefail && xcodebuild test \
  -scheme KlineTrainerContracts-Package \
  -destination 'platform=macOS' \
  -only-testing:KlineTrainerContractsTests \
  -only-testing:KlineTrainerPersistenceTests \
  -clonedSourcePackagesDirPath "$PINNED_PACKAGES" \
  -disableAutomaticPackageResolution \
  -skipPackageUpdates \
  -derivedDataPath "/tmp/host-derived-$RUN_ID" \
  -resultBundlePath "/tmp/host-$RUN_ID.xcresult")

(cd ios/Contracts && set -o pipefail && xcodebuild test \
  -scheme KlineTrainerContracts-Package \
  -destination 'platform=macOS' \
  -enableThreadSanitizer YES \
  -only-testing:KlineTrainerPersistenceTests/CacheCorruptM1PreservationAndRepairTests \
  -only-testing:KlineTrainerPersistenceTests/CacheReadLeaseConcurrencyTests \
  -only-testing:KlineTrainerPersistenceTests/CoordinatorVersionedLifecycleTests \
  -clonedSourcePackagesDirPath "$PINNED_PACKAGES" \
  -disableAutomaticPackageResolution \
  -skipPackageUpdates \
  -derivedDataPath "/tmp/tsan-derived-$RUN_ID" \
  -resultBundlePath "/tmp/tsan-$RUN_ID.xcresult")
```
Expected: All existing & new Contracts + Persistence tests PASS, 0 TSan data races, 0 `Sources/` compiler warnings.

- [ ] **Step 2: Run Mac Catalyst Strict Gate, Baseline Sync, and Generic iOS Simulator App Build**

Run from repository root with unique `RUN_ID` and distinct derived/result bundles (`$PINNED_PACKAGES` pinned to `GRDB.swift 6.29.3` / `ZIPFoundation 0.9.20`):
```bash
RUN_ID="wp-a10-vl-$(date +%Y%m%d-%H%M%S)-$$"
PINNED_PACKAGES="${PINNED_PACKAGES:-/tmp/kline-pinned-packages}"
CAT_DERIVED="/tmp/cat-derived-$RUN_ID"
CAT_LOG="/tmp/catalyst-$RUN_ID.log"
CAT_XCRESULT="/tmp/catalyst-$RUN_ID.xcresult"
APP_DERIVED="/tmp/app-derived-$RUN_ID"
APP_XCRESULT="/tmp/app-build-$RUN_ID.xcresult"
APP_LOG="/tmp/app-build-$RUN_ID.log"

(cd ios/Contracts && set -o pipefail && xcodebuild test \
  -scheme KlineTrainerContracts-Package \
  -destination 'platform=macOS,variant=Mac Catalyst' \
  -only-testing:KlineTrainerContractsTests \
  -clonedSourcePackagesDirPath "$PINNED_PACKAGES" \
  -disableAutomaticPackageResolution \
  -skipPackageUpdates \
  -derivedDataPath "$CAT_DERIVED" \
  -resultBundlePath "$CAT_XCRESULT" 2>&1 | tee "$CAT_LOG")
```
Inspect actual verified counts from `$CAT_LOG` and `xcrun xcresulttool get test-results tests --path "$CAT_XCRESULT" --format json` (live baseline: `3158` SwiftTesting / `292` UIKit / `128` XCTest):
- Update `.github/scripts/catalyst-total-baseline.txt` and `docs/superpowers/acceptance/2026-09-01-finalize-alert-truthful-exit.md` (`跨轮累计 1864→<new_total>`) only with the actual verified `swift-testing` count (leaving `19 条源码守卫` / `12 条真行为测试` and `FinalizeFailureAlertSourceGuardTests` intact);
- Regenerate `.github/scripts/catalyst-uikit-baseline.txt` via `python3 .github/scripts/uikit-expected-tests.py > .github/scripts/catalyst-uikit-baseline.txt` ONLY if `#if canImport(UIKit)` test names changed;
- Whenever verified test counts or UIKit test identities change, sync `.github/scripts/fixtures/pass-main-current.log` (semantically redacted current Catalyst log, zero private paths/user data), `.github/scripts/fixtures/all-passed.tests.json` (trimmed/redacted JSON from real `$CAT_XCRESULT` via `catalyst-result-tests.sh` preserving real test nodes), and `.github/scripts/catalyst-gate.test.sh` (live baseline assertion & count note) — NEVER altering frozen legacy/negative fixtures (`uikit-expected-tests.frozen.txt`, `total-baseline-frozen.txt`, `pass-ci-format.log`, `missing-*`, `echo-only-*`, `sources-warning.log`, `stdout-spoof.*`, `suite-name-collision.tests.json`, etc.) or loosening `DELTA=30` / gate checks;
```bash
bash .github/scripts/catalyst-gate.test.sh
CATALYST_RESULT_BUNDLE="$CAT_XCRESULT" bash .github/scripts/catalyst-gate.sh "$CAT_LOG"
# If gate scripts or fixtures changed, also verify:
bash .github/scripts/catalyst-gate-judgment-check.sh

set -o pipefail && xcodebuild build \
  -project ios/KlineTrainer/KlineTrainer.xcodeproj \
  -scheme KlineTrainer \
  -destination 'generic/platform=iOS Simulator' \
  -clonedSourcePackagesDirPath "$PINNED_PACKAGES" \
  -disableAutomaticPackageResolution \
  -skipPackageUpdates \
  -derivedDataPath "$APP_DERIVED" \
  -resultBundlePath "$APP_XCRESULT" \
  CODE_SIGNING_ALLOWED=NO 2>&1 | tee "$APP_LOG"
grep -F "** BUILD SUCCEEDED **" "$APP_LOG"
```
Expected: `GATE PASS` (`Sources/` 0 warnings), `catalyst-gate.test.sh` PASS, `** BUILD SUCCEEDED **`.

- [ ] **Step 3: Run Backend Local Full Suite & Quality/Lint Checks**

Run from repository root:
```bash
(cd backend && python3 -m pytest tests/ -q -rs)
./scripts/quality-check.sh --incremental --swift --python --shell --base origin/main --head HEAD --enforce-mode observe
```
Expected: All runnable local backend tests PASS (`0 failed`; record any genuine Linux-only or unavailable local Docker/PostgreSQL skips explicitly without masking errors). Quality check reports zero unresolved maintainability/complexity blockers. Strict 0-skipped / 0-failed / 0-errored Ubuntu Backend CI runs on GitHub Actions after PR creation.

- [ ] **Step 4: Run Simulator Synthetic Evidence & Independent Visual Gate**

Install and boot the Debug app on an iPhone/iPad Simulator using the synthetic `#if DEBUG` fixture modes authored in Task 5 (`SIMCTL_CHILD_KLINE_SEED_FIXTURE=1` + `SIMCTL_CHILD_KLINE_LEDGER_SCENARIO=...`, zero real user/market data) across the real affected user journeys:
1. `v1HealthyResume`: `.m1` (`writerVersion = 1`) training & resume preserves `anonymousResumeSubtitle` blind privacy and causal epoch folding;
2. `v1CorruptDualSlots`: corrupt/unresumable `.m1` `pending_training` & `pending_replay` slots in `HomeView` and `HistoryActionSheet` display truthful diagnostic reason + explicit `Raw CAS` discard (never silent fresh start);
3. `v1UnableToForceClose`: unable-to-force-close (`100 @ 0.01` rem `2`) displays `"无法完成强平结算（卖出费用超过当前可用资金）"` with `"打开复盘查看"` (read-only) and `"显式放弃本局（不动用周期余额）"` (epoch balance untouched), plus `"—"` on non-finite / overflow metric display;
4. Capture time-ordered screenshots for **Independent Visual Review (`PASS` required before Pre-PR Review)**; note physical-device sign-off remains pending if no physical device is attached.

- [ ] **Step 5: Local Verified Baseline Commit -> Pre-PR Gate -> PR & Remote CI**

After all local checks (Steps 1–4) and Independent Visual Review `PASS`, commit only verified baseline/acceptance/status updates on `feat/wp-a10-versioned-ledger` (do NOT push or open PR yet):
```bash
git add .github/scripts/ docs/superpowers/acceptance/2026-09-01-finalize-alert-truthful-exit.md PROJECT_STATUS.md
git commit -m "chore(gates): sync verified Catalyst baselines and WP-A10-VersionedLedger status"
```
Then follow the remaining delivery gates in exact order:
1. **Full-Branch Independent L3 Pre-PR Review `PASS`** (mandatory before creating PR);
2. Open PR against `main`;
3. Pass all remote GitHub required CI checks: Ubuntu Backend strict suite (0 skipped / 0 failed / 0 errored), Mac Catalyst gate, iOS App build, Schema/OpenAPI/Smoke checks;
4. Project CODEOWNERS approval (`@agateuu1234-bit`) before merge.
