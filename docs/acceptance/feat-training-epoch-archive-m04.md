# M0.4 AppError 边界翻译验收证据：Training Epoch & Capital Ledger Archive (P4)

对应契约：`docs/governance/m04-apperror-translation-gate.md`

## Gate 2（静态守卫扫描）

- 脚本：`scripts/check_p4_apperror_gate.sh`
- 自测：`tests/scripts/test-check-p4-apperror-gate.sh`
- 覆盖文件（共 9 份持久层与组合根边界文件）：
  1. `ios/Contracts/Sources/KlineTrainerPersistence/DefaultAppDB.swift`
  2. `ios/Contracts/Sources/KlineTrainerPersistence/DefaultAppDB+EpochRepository.swift`
  3. `ios/Contracts/Sources/KlineTrainerPersistence/Internal/EpochRepositoryImpl.swift`
  4. `ios/Contracts/Sources/KlineTrainerPersistence/Internal/SettingsDAOImpl.swift`
  5. `ios/Contracts/Sources/KlineTrainerPersistence/Internal/PendingReplayRepositoryImpl.swift`
  6. `ios/Contracts/Sources/KlineTrainerPersistence/Internal/PendingTrainingRepositoryImpl.swift`
  7. `ios/Contracts/Sources/KlineTrainerPersistence/Internal/RecordRepositoryImpl.swift`
  8. `ios/Contracts/Sources/KlineTrainerPersistence/AppContainer.swift`
  9. `ios/Contracts/Sources/KlineTrainerPersistence/DebugFixtures/AppContainer+DebugSeed.swift`

## Gate 1（运行时失败注入矩阵）

| Boundary / API | Failure Mode | Concrete Runtime Injection | Expected `AppError` Case | Test Function |
| --- | --- | --- | --- | --- |
| `DefaultAppDB.init(dbPath:)` | Grandparent path is a regular file (`createDirectory` error) | `blocker/nested/app.sqlite` | `.persistence(.ioError("io_error"))` | `EpochRepositoryTests.defaultAppDB_init_gate1_allFailureModes` |
| `DefaultAppDB.init(dbPath:)` | Immediate parent path is a regular file (`SQLITE_CANTOPEN`) | `blocker/app.sqlite` | `.persistence(.ioError("sqlite_cantopen"))` | `EpochRepositoryTests.defaultAppDB_init_gate1_allFailureModes` |
| `DefaultAppDB.init(dbPath:)` | Non-SQLite file header (`SQLITE_NOTADB`) | Corrupt bytes in `corrupt.sqlite` | `.persistence(.dbCorrupted)` | `EpochRepositoryTests.defaultAppDB_init_gate1_allFailureModes` |
| `DefaultAppDB.init(dbPath:)` / mapping | `SQLITE_FULL` disk exhaustion | `PRAGMA max_page_count = 1` in `prepareDatabaseHook` | `.persistence(.diskFull)` | `EpochRepositoryTests.defaultAppDB_init_gate1_allFailureModes` |
| `EpochRepository.activeEpoch` / `activeBalance` | Dropped table / missing `total_capital` with `allows_missing_total_capital == 0` | `DROP TABLE training_epochs` / delete `total_capital` after reset | `.persistence(.ioError("sqlite_error_1"))` / `.persistence(.dbCorrupted)` | `EpochRepositoryTests.gate1_completeRepositoryFailureInjectionMatrix`, `t1_finalize_capitalTruth_revision_and_bankruptcy` |
| `EpochRepository.{listEpochs,statistics,listRecords,loadLedgerSnapshot,loadLedgerSnapshotIgnoringPending,repairActiveEpochPreservingSettings}` | Missing schema object | `DROP TABLE training_epochs` | `.persistence(.ioError("sqlite_error_1"))` | `EpochRepositoryTests.gate1_completeRepositoryFailureInjectionMatrix` |
| `EpochRepository.updateEpochMetadata` | Length exceeds limit (`> 30` / `> 120`) | `customName` / `note` over limit | `.internalError(module: "P4-Epoch", ...)` | `EpochRepositoryTests.t3_t4_metadata_deleteCascade_rollback_and_snapshot` |
| `EpochRepository.deleteArchivedEpoch` | Active epoch target or SQLite abort trigger | Active epoch ID or `BEFORE DELETE RAISE(ABORT)` trigger | `.internalError(module: "P4-Epoch", ...)` / `.persistence(.ioError("sqlite_error_19"))` | `EpochRepositoryTests.t3_t4_metadata_deleteCascade_rollback_and_snapshot` |
| `RecordRepository.insertRecord` | Target epoch archived | `epochId` pointing to `.archived` epoch | `.internalError(module: "P4-Epoch", ...)` | `EpochRepositoryTests.gate1_completeRepositoryFailureInjectionMatrix` |
| `RecordRepository.loadRecordBundle` | Unknown record ID | `loadRecordBundle(id: 999_999)` | `.persistence(.dbCorrupted)` | `EpochRepositoryTests.gate1_completeRepositoryFailureInjectionMatrix` |
| `SessionFinalizationPort.finalizeSession` | `SQLITE_FULL` / bankrupt `0` / missing `total_capital` / stale revision / unbound epoch / drift | `PRAGMA max_page_count = 1` / `0` balance / deleted key / mismatch | `.persistence(.diskFull)` / `.trade(.insufficientCash)` / `.persistence(.dbCorrupted)` / `.internalError` | `SessionFinalizationPortTests.test_finalize_failure_rolls_back_both_effects`, `EpochRepositoryTests.t1_finalize_capitalTruth_revision_and_bankruptcy` |
| `PendingTrainingRepository.{savePending,loadPending,clearPending}` | Corrupt Base64 / dropped table | Malformed `position_data` / `DROP TABLE pending_training` | `.persistence(.dbCorrupted)` / `.persistence(.ioError("sqlite_error_1"))` | `EpochRepositoryTests.t3_t4_metadata_deleteCascade_rollback_and_snapshot`, `gate1_completeRepositoryFailureInjectionMatrix` |
| `PendingReplayRepository.{saveReplay,loadReplay,loadReplaySlotInfo,clearReplay,clearReplay(ifRecordId:)}` & `clearPendingSlots` | Orphan `record_id` / dropped table | Deleted record replay insert / `DROP TABLE pending_replay` | `.internalError` / `.persistence(.ioError("sqlite_error_1"))` | `EpochRepositoryTests.t3_t4_metadata_deleteCascade_rollback_and_snapshot`, `gate1_completeRepositoryFailureInjectionMatrix` |
| `ReviewArchiveRepository` (all 10 methods) | Corrupt JSON decode / write triggers / dropped table on `loadMarkers`/`reviewMarker` | Malformed JSON / `BEFORE INSERT/UPDATE/DELETE RAISE(ABORT)` / `DROP TABLE review_archive` | `.persistence(.dbCorrupted)` / `.persistence(.ioError("sqlite_error_19"))` / `.persistence(.ioError("sqlite_error_1"))` | `EpochRepositoryTests.gate1_completeRepositoryFailureInjectionMatrix` |
| `SettingsDAO` & `TrainingResetPort` (all 6 methods) | Out-of-range capital / dropped `settings` table | `toCapital: 1_000` / `DROP TABLE settings` | `.internalError` / `.persistence(.ioError("sqlite_error_1"))` | `EpochRepositoryTests.t2_reset_updateInitialCapital_and_repair`, `gate1_completeRepositoryFailureInjectionMatrix` |
| `AcceptanceJournalDAO` (all 3 methods) | Dropped table | `DROP TABLE download_acceptance_journal` | `.persistence(.ioError("sqlite_error_1"))` | `EpochRepositoryTests.gate1_completeRepositoryFailureInjectionMatrix` |
| `SettingsStore.{serializeLedgerMutation,updateInitialCapitalAndReset}` | `CancellationError` / `AppError` / foreign non-`AppError` / port atomic failure | `ForeignBoom` & `FakeTrainingResetPort.error` | `CancellationError` / exact `AppError` / `.persistence(.ioError("ledger_mutation_failed"))` | `SettingsStoreProductionTests.serializeLedgerMutation_propagatesCancellationAndTranslatesForeignErrors`, `updateInitialCapitalAndReset_isAtomicOnPortFailure` |
