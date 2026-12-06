# C1.5 · `v3-iOS` 9 周期全周期引擎升级与双端 Contract 1.19 对齐 Implementation Plan

- **Design Spec**: `docs/superpowers/specs/2026-12-06-ios-v3-1m-9periods-design.md` (L3 Spec Review R3: **PASS**)
- **Branch / Worktree**: `feat/ios-v3-1m-9periods` (`/Users/maziming/orca/workspaces/Prj_Kline trainer/轨道C`)
- **Governance**: `Workflow Routing V1.0.0` W3, `Review Routing V1.7.1`, `engineering-quality`, `Superpowers`
- **Hard Isolation Boundaries**:
  - **⛔ Track A (`A1.5`)**: NEVER touch `DrawingGlobalDefaults.swift`, `DrawingSession.swift`, `DrawingEditRouter.swift`, `DrawingSettingsPopover.swift`, `SettingsDrawingDefaultsView.swift`.
  - **⛔ Track B (`B2`)**: NEVER touch `Geometry.swift`, `ChartPanelFrames`, `KLineView+Candles*`, `KLineView+Volume*`, `KLineView+MACD*`, `SettingsStore*`, `SettingsPanel*`. In `RenderStateBuilder.swift`, adhere strictly to Design Spec §2.2 (atomic-clock extraction/`atomic:` plumbing plus the narrow `isInProgressAggregate` sparse-axis close-boundary zero-lookahead guard; zero viewport geometry, padding/margin, indicator calculation, or visible-range edits). In `TrainingEngine.swift`, only touch atomic-clock initialization/lookups/render call-sites; do not touch indicator ranges, margins, or unrelated ledger behavior.
  - **⛔ Backend Generator / Fixtures / NAS**: NEVER touch `generate_training_sets.py`, `qmt_resample.py`, `qmt_ingest.py`, `training_set_validate.py`, `backend/app/*.py`, `backend/sql/schema.sql`, `.zip` fixture bytes, or Feiniu NAS. Never edit frozen baseline `AppDBMigrations.v1_4_baselineDDL` or `ios/sql/app_schema_v1.sql`.

---

## Slice 1 — `Period` 9 周期扩展、6 处 `switch` 补全与 `Asia/Shanghai` 统一时区

**Scope Files**:
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Models/Models.swift` (`enum Period`: add `.m1 = "1m"`, `.m5 = "5m"`, `.m30 = "30m"`).
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Models/TrainingSetPeriodSemantics.swift` (`closeLabelledPeriods` -> `{.m1, .m3, .m5, .m15, .m30, .m60}`, `periodEnd` switch cases `.m1/.m5/.m30`).
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Drawing/TimeRulerMetrics.swift` (`fallbackDays`: `.m1: / 240.0 * 1.4`, `.m5: / 48.0 * 1.4`, `.m30: / 8.0 * 1.4`).
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/AxisGridLayout.swift` (`:37` `TrainingSetPeriodSemantics.shanghaiTimeZone`, `formatter`, `periodLabel`: `"1分"`, `"5分"`, `"30分"`).
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/CrosshairLayout.swift` (`:44` `TrainingSetPeriodSemantics.shanghaiTimeZone`).
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/CrosshairSidebarContent.swift` (`:121` exhaustive `isIntraday` without `default:`, `:128, 135` `TrainingSetPeriodSemantics.shanghaiTimeZone`).
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/TradeActionBar.swift` (`shortLabel`: `"1分"`, `"5分"`, `"30分"`).
- Note: `DebugFixtureData.swift:172-178` intentionally retains `default:` for v2 6-period intraday cases.

**TDD Steps**:
1. **RED**: Add unit tests in `ModelsTests.swift` and `TrainingSetPeriodSemanticsTests.swift` verifying 9-case `Period.allCases`, `.m1/.m5/.m30` rawValues & `Codable` roundtrip (plus legacy 6-period JSON decoding), `fallbackDays`, `periodLabel`, `shortLabel`, `isIntraday`, and `Asia/Shanghai` formatter timezone identifier in `AxisGridLayout`/`CrosshairLayout`/`CrosshairSidebarContent`. Run `swift test --package-path ios/Contracts --filter "ContractVersionTests|EnumRoundTripTests|AdditionalCodableRoundTripTests|TrainingSetPeriodSemanticsTests"` and verify failure before implementation.
2. **GREEN**: Update all 7 source files cleanly without leaving any non-exhaustive switch or fixed GMT+8 timezone in those 4 sites.
3. **VERIFY**: `swift test --package-path ios/Contracts --filter "ContractVersionTests|EnumRoundTripTests|AdditionalCodableRoundTripTests|TrainingSetPeriodSemanticsTests|AxisGridLayout|CrosshairLayout|CrosshairSidebarContentTests|TradeActionBarContentTests"`.

---

## Slice 2 — 完整 ZIP 校验与 `v2 / v3` 双版本下载验收 + 共享读取边界 + DebugSeed

**Scope Files**:
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/DownloadAcceptance/ZipExtracting.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerPersistence/DefaultZipExtractor.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Persistence/TrainingSetDBFactory.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerPersistence/DefaultTrainingSetDBFactory.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Persistence/TrainingSetReader.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerPersistence/DefaultTrainingSetReader.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Models/TrainingSetPeriodSemantics.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerPersistence/DefaultTrainingSetDataVerifier.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/DownloadAcceptance/DownloadAcceptanceRunner.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator.swift` (`:285` use `supportedSchemaVersions`)
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/CacheManagementService.swift` (`:28` use `supportedSchemaVersions`)
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/PreviewFakes/InMemoryFakes.swift` & `ios/Contracts/Sources/KlineTrainerContracts/PreviewFakes/PreviewTrainingSetReader.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerPersistence/DebugFixtures/DebugFixtureData.swift`, `DebugTrainingSetWriter.swift`, `AppContainer+DebugSeed.swift`
- Modify Tests: `DefaultZipExtractorTests.swift`, `DefaultTrainingSetDBFactoryTests.swift`, `DefaultTrainingSetReaderTests.swift`, `DefaultTrainingSetDataVerifierTests.swift`, `TrainingSetPeriodSemanticsTests.swift`, `PreviewTrainingSetReaderTests.swift`, `DownloadAcceptanceRunnerTests.swift`, `DownloadAcceptanceRunnerDetailedTests.swift`, `DownloadAcceptanceRunnerIntegrationTests.swift`, `HappyPathIntegrationTests.swift`, `CoordinatorDiskEvictionRedlineTests.swift`, `AppRouterCacheManagementTests.swift`, `DebugFixtureDataTests.swift`, `DebugTrainingSetWriterTests.swift`, `AppContainerDebugSeedTests.swift`.

**Key Implementation Details**:
1. **`DefaultZipExtractor`**:
   - Pre-check file size `0 < fileSize <= 64 * 1024 * 1024` (64 MiB).
   - Parse EOCD (`PK\x05\x06`): `eocdOffset + 22 + commentLength == fileSize`, `diskNumber == 0`, `cdStartDisk == 0`, `diskEntries == 1`, `totalEntries == 1`, **`cdOffset + cdSize == eocdOffset`** (zero trailing or unaccounted bytes).
   - Parse single CD header (`PK\x01\x02`) at `cdOffset`: verify **`46 + cdNameLen + cdExtraLen + cdCommentLen == cdSize`**, reject bit-0 encrypted flag, require `cdMethod ∈ {0, 8}`, `cdUncompressedSize <= 64 * 1024 * 1024`, non-directory/non-symlink external attrs, non-empty raw filename without `\0`/`/`/`\`/`..`, `.db` or `.sqlite` suffix.
   - Parse LFH (`PK\x03\x04`) at `cdLocalHeaderOffset` matching `backend/training_set_zip.py:134-159, 210-211, 249-256`: `cdLocalHeaderOffset >= 0`, `hdrEnd + localNameLen + localExtraLen <= cdOffset`, `dataStart + cdCompressedSize <= cdOffset`, `localFlags == cdFlags`, `localMethod == cdMethod`, `localFilenameBytes == cdFilenameBytes`, and when `flags & 0x08 == 0` exact `localCRC == cdCRC && localCSize == cdCSize && localUSize == cdUSize`; when `flags & 0x08 != 0` require every one in `{0, cdValue}` (rejecting nonzero conflict).
   - Stream extract via `archive.extract(entry, skipCRC32: false, consumer:)` tracking actual byte count (`<= 64 MiB` and `<= cdUncompressedSize`); on completion require **`totalBytes == cdUncompressedSize`** and **`computedCRC == cdCRC32`**. Support injectable byte limit for unit testability.
2. **`TrainingSetDBFactory` & `DefaultTrainingSetDBFactory`**:
   - Set `TRAINING_SET_SCHEMA_VERSION = 3` and `SUPPORTED_TRAINING_SET_SCHEMA_VERSIONS: Set<Int> = [2, 3]`.
   - `DefaultTrainingSetDBFactory.openAndVerify(file:supportedSchemaVersions:)`: compute `allowed = supportedSchemaVersions.intersection(SUPPORTED_TRAINING_SET_SCHEMA_VERSIONS)`, reject empty `allowed` **before opening SQLite**; read `PRAGMA user_version` before touching tables; require both `SUPPORTED_TRAINING_SET_SCHEMA_VERSIONS.contains(uv)` and `supportedSchemaVersions.contains(uv)`, else `.trainingSet(.versionMismatch(expected: allowed.sorted().last!, got: uv))`; verify **`meta` has exact 1 row** (`0` rows -> `.trainingSet(.emptyData)`, `>= 2` rows -> `.persistence(.dbCorrupted)`) with non-empty fields & valid date range, verify **`klines` table exists with all required columns** (`period`, `datetime`, `open`, `high`, `low`, `close`, `volume`, `amount`, `global_index`, `end_global_index`, etc. via `PRAGMA table_info(klines)`), else `.persistence(.dbCorrupted)`; inject `userVersion` into `DefaultTrainingSetReader(queue: ..., cachedMeta: ..., schemaVersion: userVersion)`.
   - `TrainingSetDBFactory` default extension: only forward legacy v2 mocks when `supportedSchemaVersions.contains(2)` (`try openAndVerify(file: file, expectedSchemaVersion: 2)` + verify `SUPPORTED_TRAINING_SET_SCHEMA_VERSIONS.contains(reader.schemaVersion) && supportedSchemaVersions.contains(reader.schemaVersion)`); immediately throw `.trainingSet(.versionMismatch)` for `[3]`, `[4]`, or `[]`.
3. **`TrainingSetReader`、`TrainingSetPeriodSemantics`、`DefaultTrainingSetReader`、`DownloadAcceptanceRunner`、`Preview` & `DebugSeed`**:
   - `TrainingSetReader` adds `var schemaVersion: Int { get }` with default extension returning `2` (legacy v2 mock compatibility).
   - `DefaultTrainingSetReader`: add `schemaVersion: Int? = nil` parameter on `init(queue:cachedMeta:schemaVersion:)` (preserving signature with default; falls back to reading SQLite `PRAGMA user_version` when `nil`), exposing `public let schemaVersion: Int`. `loadAllCandles()` returns `[:]` for 0 SQL rows, else validates via `validateAllCandles(..., schemaVersion: schemaVersion, requireCompletePeriods: true)`.
   - `PreviewTrainingSetDBFactory` & `PreviewTrainingSetReader` bind a single shared explicit `schemaVersion: Int = 2` (checked against `supportedSchemaVersions` on open, and `PreviewTrainingSetReader` validates its candles via `validateAllCandles(..., schemaVersion: schemaVersion, requireCompletePeriods: false)` rather than inferring version from candles).
   - `TrainingSetPeriodSemantics`: add `atomicPeriod(forSchemaVersion:)`, `requiredPeriods(forSchemaVersion:)`, `resolveAtomicPeriod(in:)`, `resolveAtomicCandles(in:)`, `minutesPerAtomicTick(forSchemaVersion:) -> Double?` (`2 -> 3.0`, `3 -> 1.0`, `other -> nil`), `validateAllCandles(_:schemaVersion:requireCompletePeriods:)` (rejects unsupported `schemaVersion` unconditionally with `.dbCorrupted`; if `data.isEmpty`: throws `.dbCorrupted` when `requireCompletePeriods == true`, returns `()` when `false`; enforces full 6-period `v2` or 9-period `v3` w/ `.m3.globalIndex == nil`), plus legacy `validateAllCandles(_ data:)` overload (`contains(.m1/.m5/.m30)` -> `3` else `2`, `requireCompletePeriods: false`).
   - `DownloadAcceptanceRunner` validates `SUPPORTED_TRAINING_SET_SCHEMA_VERSIONS.contains(meta.schemaVersion)` -> opens with `expectedSchemaVersion: meta.schemaVersion` -> asserts `reader.schemaVersion == meta.schemaVersion` in both `run(meta:leaseId:)` and `verifyDatabaseAndData`.
   - `DefaultTrainingSetDataVerifier`: reads `required = TrainingSetPeriodSemantics.requiredPeriods(forSchemaVersion: reader.schemaVersion)`; **if `nil`, throws `AppError.trainingSet(.versionMismatch(expected: TRAINING_SET_SCHEMA_VERSION, got: reader.schemaVersion))`**; loops over `required` periods enforcing `>= 30 before` and `>= 8 monthly post-start`.
   - **`DebugSeed` (`v2` policy)**: `DebugFixtureData.Seed` adds `public let schemaVersion: Int = 2`; `DebugTrainingSetWriter.write(seed:to:)` writes `PRAGMA user_version = \(seed.schemaVersion)`; `AppContainer+DebugSeed.swift:138` passes `schemaVersion: seed.schemaVersion` into `TrainingSetMetaItem`.
4. **Test Migrations**:
   - Pin all legacy v2 fixtures (`DownloadAcceptanceRunnerIntegrationTests`, `DefaultTrainingSetDBFactoryTests`, `DefaultTrainingSetReaderTests`, `HappyPathIntegrationTests`, `DefaultTrainingSetDataVerifierTests`, `CoordinatorDiskEvictionRedlineTests`, `DebugFixtureDataTests`, `DebugTrainingSetWriterTests`, `AppContainerDebugSeedTests`) to explicit `v2` / `seed.schemaVersion` and `requiredPeriods(forSchemaVersion: 2)!` (complete 6-period fixtures — all negative SQLite tests in `DefaultTrainingSetReaderTests.swift`, including `:607-628` bad `ma66`, start from a valid complete 6-period or 9-period package so missing periods never mask targeted errors).
   - Rebuild `verifierValidCandles` to satisfy strict C1 bucket alignment across all 6 v2 periods; derive 29-before from that same valid baseline.
   - Migrate `PreviewTrainingSetReaderTests.swift:69-132` from `expectedSchemaVersion: 1` to matching `2` (+ version-mismatch test).

**TDD Steps**:
1. **RED**: Add failing tests for ZIP EOCD/CD-span/LFH bit-3/data-overlap/CRC mismatch/dir/symlink/bomb, DBFactory `[2,3]` / `expectedSchemaVersion: 4` rejection / legacy adapter rejecting `[3]`, `validateAllCandles` strict vs sparse empty & `v3` `.m3.globalIndex != nil` rejection, and `DownloadAcceptanceRunner` lease-version mismatch (`v3` lease + `v2` SQLite and vice versa).
2. **GREEN**: Implement Slice 2 changes & migrate existing deterministic v2 test fixtures.
3. **VERIFY**: `swift test --package-path ios/Contracts --filter "DefaultZipExtractorTests|DefaultTrainingSetDBFactoryTests|DefaultTrainingSetReaderTests|DefaultTrainingSetDataVerifierTests|TrainingSetPeriodSemanticsTests|PreviewTrainingSetReaderTests|DownloadAcceptanceRunnerTests|DownloadAcceptanceRunnerDetailedTests|DownloadAcceptanceRunnerIntegrationTests|HappyPathIntegrationTests|CoordinatorDiskEvictionRedlineTests|AppRouterCacheManagementTests|DebugFixtureDataTests|DebugTrainingSetWriterTests|AppContainerDebugSeedTests"`.

---

## Slice 3 — AppDB Migration `0012`、端到端仓储溯源、代际限定缓存与交易诊断归一化

**Scope Files**:
- Create: `ios/Contracts/Sources/KlineTrainerPersistence/Internal/AppDBMigrations+0012.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerPersistence/Internal/AppDBMigrations.swift` (register `0012_v1.19_trainingset_clock` after `0011`; **do NOT modify `v1_4_baselineDDL` or `ios/sql/app_schema_v1.sql`**).
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/AppState.swift` (`TrainingRecord`, `PendingTraining`, `PendingReplay` add `public let trainingSetSchemaVersion: Int` defaulting to `2`, Codable `decodeIfPresent ?? 2`).
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Persistence/PendingReplayRepository.swift` (`ReplaySlotInfo` adds `trainingSetSchemaVersion: Int = 2`).
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Persistence/PendingTrainingRepository.swift` (`PendingSlotAtomicEvicting`: add `clearPendingSlots(matchingFilename: String, schemaVersion: Int)` + keep compatibility overload if needed).
- Modify: `ios/Contracts/Sources/KlineTrainerPersistence/Internal/RecordRepositoryImpl.swift` (`insertRecord` & `recordFromRow` read/write `training_set_schema_version`).
- Modify: `ios/Contracts/Sources/KlineTrainerPersistence/Internal/PendingTrainingRepositoryImpl.swift` (`savePending` & `loadPending` read/write `training_set_schema_version`).
- Modify: `ios/Contracts/Sources/KlineTrainerPersistence/Internal/PendingReplayRepositoryImpl.swift` (`saveReplay`, `loadReplay`, `loadReplaySlotInfo` read/write `training_set_schema_version`).
- Modify: `ios/Contracts/Sources/KlineTrainerPersistence/DefaultAppDB.swift` (`clearPendingSlots(matchingFilename:schemaVersion:)` SQL filtering by `AND training_set_schema_version = ?`, preserving existing `clearPendingSlots(matchingFilename:)`).
- Modify: `ios/Contracts/Sources/KlineTrainerPersistence/DefaultFileSystemCacheManager.swift` (`cacheURL(forId:filename:schemaVersion:)`: `v <= 2` -> `<id>__<filename>`, `v >= 3` -> `<id>__v<v>__<filename>`; `listAvailableLocked` strips `v<N>` iff `parts.count >= 3` and `parts[1] == "v\(schemaVersion)"`; `touch` & `delete` use `file.schemaVersion`).
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/PendingSlotCleaner.swift`, `TrainingSessionCoordinator.swift`, `TrainingSessionCoordinator+Replay.swift`, `TrainingSessionCoordinator+Review.swift`, `ios/Contracts/Sources/KlineTrainerContracts/App/AppRouter.swift` (propagate **`file.schemaVersion`** on `startNewSession` into `PendingTraining(trainingSetSchemaVersion: file.schemaVersion)` & `TrainingRecord(trainingSetSchemaVersion: ...)`, and in `PendingSlotCleaner.buildRecord`; generation-exact lookup `cachedFile(filename:expectedSchemaVersion:)`, strict `openAndVerify(..., expectedSchemaVersion:)`, never fallback across generations, generation-scoped `clearPendingSlots`, generation-accurate `inspectCachedItems` / deletion protection preserving `CacheProtectionState.known(Set<String>)`).
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/AnalyticsTradeDiagnostics.swift` & `AnalyticsTradeDiagnosticsCardView.swift` (`:30` `"240 分钟 = 1 交易日 · 单局独立 FIFO 配对"`):
  - `processSession` reads `record.trainingSetSchemaVersion`; looks up `TrainingSetPeriodSemantics.minutesPerAtomicTick(forSchemaVersion:)`: if `nil`, exclude record from duration aggregation and set `hasUnsupportedClockRecords = true`; otherwise accumulate `(op.globalTick - entryTick) * minutesPerTick` into `winMinutes`/`lossMinutes`.
  - Expose `winAvgMinutes: Double?`, `lossAvgMinutes: Double?`, `hasUnsupportedClockRecords: Bool`, plus compatible `winAvgTicks = minutes / 3.0`, `lossAvgTicks = minutes / 3.0`.
  - `formatDuration(minutes:)`: `>= 240 -> %.1f 天` (`/ 240.0`), `>= 60 -> %.1f 小时` (`/ 60.0`), else `N 分钟`.
  - **CRITICAL**: Keep `TrackDAnalyticsSourceGuardTests` passing — Foundation-only import, ZERO `!` force unwraps, and do NOT write forbidden slot table names (`pending_training`, `pending_replay`) anywhere in `AnalyticsTradeDiagnostics.swift` (including comments!).
- Modify Existing Guard/Migration Tests: `UserVersionAssertionGuardTests.swift` (`9 -> 10`), `AppDBMigrationsTests.swift`, `AppDB0005MigrationTests.swift`, `AppDB0011EpochMigrationTests.swift` (`:49` and `:75` full-migrator terminal assertions `9 -> 10`; keep partial `:69` at `8`), `Migration0009Tests.swift`, `Migration0010Tests.swift`, `PendingReplayPersistenceTests.swift`, `ReviewArchiveMigrationTests.swift`, `TrainingResetPortTests.swift` (`:76-77` `9 -> 10`), `PolylinePersistenceRoundtripTests.swift`, `GoldenWavePersistenceRoundtripTests.swift`.
- Add Tests (engine-independent / v2 coordinator + persistence + diagnostics; full v3 engine resume/replay/review execution runs immediately in Slice 4 after `TrainingEngine` generalizes atomic clock): `Migration0012Tests` (v9 -> v10 upgrade preserving historical rows as `2`, fresh install `user_version == 10`), DAO `v3` roundtrips (`RecordRepository`, `PendingTrainingRepository`, `PendingReplayRepository.loadReplaySlotInfo`), `DefaultFileSystemCacheManager` same-`(id, filename)` v2+v3 coexistence/same-gen replacement, coordinator v2 resume/replay/review + missing-target-generation `.fileNotFound` rejection when only wrong generation exists + generation-isolated `clearPendingSlots`, and `AnalyticsTradeDiagnosticsTests` (`v3` 240 ticks == 1.0 天, mixed v2+v3, post-eviction stability, unsupported `schemaVersion == 99` excluded with `hasUnsupportedClockRecords == true`).

**TDD Steps**:
1. **RED**: Write migration `0012` test, DAO `v3` roundtrip tests, cache coexistence test, coordinator wrong-generation `.fileNotFound` / isolated slot-cleaning tests, and `AnalyticsTradeDiagnostics` `v3`/mixed/unsupported tests. Run targeted tests -> fail.
2. **GREEN**: Implement AppDB `0012`, Models + DAOs, CacheManager, Coordinator/Cleaner/AppRouter generation propagation & matching, Diagnostics, and update all 11 `user_version` test files + verify `bash scripts/check_app_schema_drift.sh`.
3. **VERIFY**: `bash scripts/check_app_schema_drift.sh && swift test --package-path ios/Contracts --filter "Migration0012|DefaultFileSystemCacheManagerTests|migration0006|pendingReplayImpl|resetAllTrainingProgress|TrainingSessionPersistenceTests|AnalyticsTradeDiagnosticsTests|TrackDAnalyticsSourceGuardTests|UserVersionAssertionGuardTests|AppDBMigrationsTests|AppDB0005MigrationTests|AppDB0011EpochMigrationTests|Migration0009Tests|Migration0010Tests|ReviewArchiveMigrationTests|TrainingResetPortTests|AppRouterCacheManagementTests"`.

---

## Slice 4 — 引擎、渲染、清理与联动层的原子时钟泛化

**Scope Files**:
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Models/TrainingSetPeriodSemantics.swift` (generalize remaining `:66-119` coverage/resolution helpers `derivedEndGlobalIndex`, `isRevealed`, `sliceRange`, etc. with `atomic:` / `atomicDatetimes:` core APIs while retaining single-line `m3:` / `m3Datetimes:` legacy forwarding wrappers).
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/PartialAggregateCandle.swift`:
  - `synthesize(original:previousCandle:atomic:tick:) -> KLineCandle?` (and `m3:` forwarding wrapper returning `KLineCandle?`).
  - Guard `guard let atomic, !atomic.isEmpty, tick >= 0, original.endGlobalIndex >= 0 else { return nil }`.
  - When `original.period == atomic[0].period`: **require `original.endGlobalIndex <= tick && tick < atomic.count`**, else return `nil` (never return future atomic candle such as index `5` at `tick == 2`); sanitize non-finite optional fields on revealed atomic candle.
  - Otherwise keep `[startIdx...clampedEnd]` aggregation & non-finite sanitization, returning `nil` if `startIdx > clampedEnd` or `startIdx >= atomic.count`.
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/RenderStateBuilder.swift` (**STRICT WHITELIST `:31-44, 63-66, 365-370, 449-450, 479-546` ONLY**: pass `atomicCandles`, handle optional `PartialAggregateCandle.synthesize` by removing unrevealed bar when `nil`).
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingEngine.swift`: extract `atomicPeriod` & `atomicCandles` via `resolveAtomicCandles(in:)`, validate 0-based `c.period == atomicPeriod && c.globalIndex == i && c.endGlobalIndex == i`, monotonic timestamps, `last.endGlobalIndex >= maxTick`, generalize `candleDatetime`, `startTick`, `price`, `performForceClose`, `propagateLinkage`, and render/marker calls (`:815-822, 1030-1035, 1127`). Leave `periodCombos`, `initialUpperPeriod (.m60)`, `initialLowerPeriod (.daily)` intact.
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/PendingSlotCleaner.swift` (`maxTick(from:)` via `resolveAtomicCandles`).
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/MarkersLayout.swift` & `ios/Contracts/Sources/KlineTrainerContracts/ChartEngine/PanLinkage.swift` (`atomic:` core + `m3:` forwarding wrapper).

**TDD Steps**:
1. **RED**:
   - Update/add `PartialAggregateCandleTests`: nil when `atomic` nil/empty, nil when atomic `original.endGlobalIndex > tick` (e.g., index 5 at tick 2), nil when aggregate `sliceStart > clampedEnd`.
   - Add controlled 8-period live `1m` engine test (`TrainingEngine.make` + `engine.holdOrObserve(panel: .upper)` + `RenderStateBuilder.make(engine: engine, panel: .lower, ...)`) asserting all 8 aggregated periods (`.m3`, `.m5`, `.m15`, `.m30`, `.m60`, `.daily`, `.weekly`, `.monthly`) update tick-by-tick without leaking future `1m` high/low/close.
   - Add full `v3` coordinator end-to-end tests (`startNewSession`, `resumeSession`, `startReplay`, `resumeReplay`, `openReview` settling `trainingSetSchemaVersion == 3` with generation coexistence) and `.m1 / .m5 / .m30` drawing, review, and pending resume/replay lossless roundtrip tests.
2. **GREEN**: Implement Slice 4 source changes cleanly, verifying hunk-by-hunk diff on `RenderStateBuilder.swift`.
3. **VERIFY**: `swift test --package-path ios/Contracts --filter "PartialAggregateCandleTests|RenderStateBuilderTests|TrainingEngineCoreTests|TrainingEngineActionsTests|TrainingEngineStartTickTests|TrainingEnginePanLinkageTests|TrainingSessionPersistenceTests|pendingReplayImpl|FindCandleIndexTests|MarkerPlacementsTests|MarkersSentinelTests|PanLinkageTests|TrainingSetPeriodSemanticsTests"`.

---

## Slice 5 — 跨端静态契约夹具与实测规模代表性 `v3` E2E 集成测试

**Scope Files**:
- Modify: `tests/contract-fixtures/training-set/README.md` (`:7, 17` clarify permanent dual-version retention for both `999002.SZ` and `999003.SZ`; zero changes to `.zip` bytes).
- Modify: `ios/Contracts/Tests/KlineTrainerPersistenceTests/CrossEndContractFixtureIntegrationTests.swift`:
  - Keep full `999002.SZ_1774972800.zip` (v2) regression green (`[2, 3]`, 6 periods, advance/trade).
  - Add full `999003.SZ_1774972800.zip` (v3) E2E fixture test: `DefaultZipExtractor` -> `DefaultTrainingSetDBFactory([2, 3])` -> `DefaultTrainingSetReader` (`schemaVersion == 3`, `.m1` 32 bars `0...31`, other 8 periods incl. `.m3` have `globalIndex == nil`, exact `endGlobalIndex` parity with `backend/tests/test_trainingset_contract_fixture.py`, coordinator `startTick == 24`, explicit assertion that no `.weekly` bar covers start tick `24`, advance + trade works).
  - Add eligibility + pilot-scale (`>= 35,000` atomic `1m` rows, full 9 periods, `>= 30 before` & `>= 8 monthly post-start`) v3 `.zip` `DownloadAcceptanceRunner` E2E test -> `DefaultTrainingSetDataVerifier` -> `DefaultFileSystemCacheManager` -> `TrainingSessionCoordinator`.
  - Add negative E2E cases: lease `3` with v2 zip & lease `2` with v3 zip -> `.versionMismatch`, lease `3` with v1 zip -> `.versionMismatch(expected: 3, got: 1)`, corrupt local v3 missing `.m5` -> `.persistence(.dbCorrupted)`.

**TDD Steps**:
1. **RED**: Add the new fixture, pilot-scale E2E, and negative mismatch tests; run `--filter CrossEndContractFixtureIntegrationTests` -> confirm red/new assertions execute.
2. **GREEN**: Finalize `README.md` wording & E2E fixture assertions until green and fast.
3. **VERIFY**: `swift test --package-path ios/Contracts --filter CrossEndContractFixtureIntegrationTests`.

---

## Slice 6 — 双端 `"1.19"` / `M0.3 = 1.6` / `v3` / `AppDB v10 (0012)` 同步收敛与守卫强化

**Scope Files**:
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Models/Models.swift` (`CONTRACT_VERSION = "1.19"`).
- Modify: `backend/qmt_pilot_db.py` (`CONTRACT_VERSION = "1.19"`).
- Modify: `backend/publish_manifest.py` (update docstrings/notes at `:97` removing C1 transition wording).
- Modify: `docs/governance/m01-schema-versioning-contract.md` (update 3 rows to `CONTRACT_VERSION = "1.19"`, `Swift 模型版本 = 1.6`, `训练集 SQLite schema = v3`, `AppDB SQLite schema = 0012_v1.19_trainingset_clock`, add `1.19` bump log & cutover note referencing `pilot_report.json` / `publish_manifest.py` without NAS writes; **keep strictly 7 `## ` headings**).
- Modify: `kline_trainer_modules_v1.4.md` (update `:144-148` matrix cells + `:401` 9-period `enum Period` + `:1882, :2239` references; remove C1 transition caveat).
- Modify: `ios/Contracts/Tests/KlineTrainerPersistenceTests/M01MatrixSyncGuardTests.swift` (assert `"1.19"` and ``0012_v1.19_trainingset_clock``, plus assert `kline_trainer_modules_v1.4.md:144-148` matrix cells match `M01`).
- Modify: `backend/tests/test_frozen_contract_texts.py`:
  - Strengthen Guard ①: keep versioned `v2` allowance & authoritative docs check; close gap where bare `3m` + exemption suffix could slip through v3 atomic monotonicity assertions; add negative test proving even with exemption suffix, asserting `.m3` atomic strictly-increasing in v3 context fails.
  - Tighten Guard ② & ③: remove C1 transition exceptions, enforce `CONTRACT_VERSION == "1.19"`, `TRAINING_SET_SCHEMA_VERSION == 3`, `SUPPORTED_TRAINING_SET_SCHEMA_VERSIONS = [2, 3]`, and ensure **mutually independent mutation self-tests** covering both `DownloadAcceptanceRunner.run` and `DownloadAcceptanceRunner.verifyDatabaseAndData` plus `TrainingSessionCoordinator` / `CacheManagementService`.
- Modify `1.18 -> 1.19` assertions: `backend/tests/test_qmt_pilot_db.py`, `backend/tests/test_publish_bundle.py`, `ios/Contracts/Tests/KlineTrainerContractsTests/ModelsTests.swift`, `RenderStateBuilderTests.swift`, `CycleFibTimeRulerIntegrationTests.swift`, `PolylinePersistenceRoundtripTests.swift`, `GoldenWavePersistenceRoundtripTests.swift`.

**TDD Steps**:
1. **RED**: Update version guard expectations (`"1.19"`, `"1.6"`, `0012`, `M01MatrixSyncGuardTests`, `test_frozen_contract_texts.py` Guard ①/②/③) -> verify failure before constants/docs are updated.
2. **GREEN**: Converge `Models.swift`, `backend/qmt_pilot_db.py`, `backend/publish_manifest.py`, `m01`, `kline_trainer_modules_v1.4.md`, and remaining version assertions.
3. **VERIFY**: `pytest backend/tests -q -rs && swift test --package-path ios/Contracts --filter "M01MatrixSyncGuardTests|ContractVersionTests|RenderStateBuilderTests|CycleFibTimeRulerIntegrationTests|PolylinePersistenceRoundtripTests|GoldenWavePersistenceRoundtripTests" && python3 tools/check_spec_consistency.py && ./scripts/acceptance/plan_1f_m0_1_schema_versioning.sh`.

---

## Final Cross-End Verification Matrix & Pre-PR Gate

1. **Hunk-Level Isolation Audit**:
   - `git diff --name-only origin/main...HEAD` -> zero Track A / backend generator / `.zip` / NAS edits; zero changes to `v1_4_baselineDDL` / `ios/sql/app_schema_v1.sql`.
   - `git diff origin/main...HEAD -- ios/Contracts/Sources/KlineTrainerContracts/Render/RenderStateBuilder.swift ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingEngine.swift` -> confirm hunk-by-hunk compliance with Track B whitelist.
2. **Full Local Suites**:
   - `bash scripts/check_app_schema_drift.sh`
   - `pytest backend/tests -q -rs`
   - `swift test --package-path ios/Contracts`
   - Mac Catalyst:
     `xcodebuild test -scheme KlineTrainerContracts-Package -destination 'platform=macOS,variant=Mac Catalyst' -only-testing:KlineTrainerContractsTests -derivedDataPath /tmp/derived -resultBundlePath /tmp/catalyst.xcresult 2>&1 | tee /tmp/catalyst-build.log`
     `bash .github/scripts/catalyst-gate.sh /tmp/catalyst-build.log`
     `bash .github/scripts/catalyst-gate.test.sh` (update `.github/scripts/catalyst-total-baseline.txt` if total test count exceeds tolerance).
   - iOS App Build (`xcodebuild build`, matching `.github/workflows/app-build.yml`).
   - `./scripts/quality-check.sh --python --swift`
   - `python3 tools/check_spec_consistency.py`
   - `./scripts/acceptance/plan_1f_m0_1_schema_versioning.sh`
3. **Commit & L2 Pre-PR Review**: Clean up any scratch files inside repo, commit on `feat/ios-v3-1m-9periods`, pass L2 Pre-PR Review on `origin/main...HEAD` diff + test outputs.

---

## Independent Plan Review Record

- **Round 1 (`kimi_k31_pro_high`, `kimi-code/k3.1-pro`, `--thinking high`)**: **FAIL** — 指出 7 项可执行性细节：`TrainingSetPeriodSemantics` `atomic:`/`m3:` 前置接口、`TrainingSetReader.schemaVersion` 与 `DebugSeed` 传承、3 处目录路径对齐、Slice 3 传播 `file.schemaVersion` 并把 v3 引擎测试收口到 Slice 4、`TrainingResetPortTests` `9 -> 10`、精确 `--filter` 标识符、以及 `DefaultTrainingSetDBFactory` 单行 `meta` / `klines` 列与 Verifier 不支持版本校验。
- **Round 2 (`kimi_k31_pro_high`, `kimi-code/k3.1-pro`, `--thinking high`)**: **FAIL** — 确认 #1–#4 与 #7 全部解决，要求补全 `AppDB0011EpochMigrationTests.swift` `:49/:75`（保持 `:69` 为 `8`）与 `ModelsTests`/`PendingReplayPersistenceTests`/`MarkersLayoutTests` 的真实 `@Suite`/函数过滤名。
- **Round 3 (`kimi_k31_pro_high`, `kimi-code/k3.1-pro`, `--thinking high`)**: **PASS**
  - Observed provider/model: `kimi-code` / `k3.1-pro`（readonly tools: `read`, `grep`; zero terminal errors）.
  - Summary: Confirmed `AppDB0011EpochMigrationTests` inventory/filter and every `--filter` identifier resolve cleanly against real test declarations with zero Track A/B isolation violations.
