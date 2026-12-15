# WP-B4: Cross-Device Sync B-Path Implementation Plan (Rev 3)

> **Architecture Spec**: [`2026-12-15-wp-b4-sync-state-stream-design.md`](../specs/2026-12-15-wp-b4-sync-state-stream-design.md) (L3 Spec Review Round 5 **PASS**)
> **Targets**: `CONTRACT_VERSION = "1.24"` | `OpenAPI = "1.9"` | `PG Migration = 0011_sync_state_stream` (17 app tables + 5 sequences in `public` / 19 required / 18 reset tables)
> **Scope Boundaries**: Strictly WP-B4 backend B-path sync + snapshot chain + M0.1 `"1.23" -> "1.24"` on strictly 7 iOS files. Zero edits to `docker-compose.prod.yml`, `DEPLOY_CLOUD.md`, `2026-08-24-qmt-nas-deployment.md`, prod/NAS ops tests, Catalyst baselines, or `project.pbxproj`.

---

## Task 1 (Slice 1): Migration `0011_sync_state_stream`, `schema.sql`, `pilot_init.sh`, `0010` Pinning & B-Path Schema Tests

### Files
- Create:
  - `backend/sql/migrations/0011_sync_state_stream/forward.sql`
  - `backend/sql/migrations/0011_sync_state_stream/rollback.sql`
  - `backend/sql/migrations/0011_sync_state_stream/rehearse.sh`
  - `backend/sql/migrations/0011_sync_state_stream/README.md`
- Modify:
  - `backend/sql/schema.sql`
  - `backend/sql/pilot_init.sh`
  - `backend/sql/migrations/0010_sync_settled_stream/rehearse.sh`
  - `backend/tests/test_schema.py` (update table count `14 -> 17`, `users` col count `15 -> 18`, replace B-path forbidden guard with exact 3 B-path table/sequence/column structural checks; leave P6b HEAD count/md5 update for Task 5 once `2026-08-24-qmt-nas-p6b-schema-shape-check.sql` is regenerated)

### Steps
1. Write failing schema AST assertions in `backend/tests/test_schema.py` (expecting 17 app tables, `sync_user_settings`/`sync_review_archives`/`sync_pending_states`, `public.sync_state_seq`, `users` 18 cols). Run `PYTHONPATH=backend pytest backend/tests/test_schema.py -k "not p6b"` to confirm Red.
2. Create `0011_sync_state_stream/forward.sql`:
   - Preflight verify all 0010 tables, `public.sync_settled_seq`, and `public.users` 15-col 0010 shape; abort if `0011` objects/columns already exist.
   - `LOCK TABLE public.users IN ACCESS EXCLUSIVE MODE`.
   - `ALTER TABLE public.users ADD COLUMN` `sync_live_review_archives`, `sync_total_review_archives`, `state_seq_watermark` (`BIGINT NOT NULL DEFAULT 0`), plus `ck_users_sync_state_nonneg` and `ck_users_sync_archives_total_ge_live`.
   - `CREATE SEQUENCE public.sync_state_seq ...`, 3 B-path tables + indexes + CHECKs.
   - Dynamic restricted-role `GRANT` block (mirroring `0010/forward.sql:322-358`) for non-superuser DML roles on `public.users` + `public.refresh_tokens`.
3. Create `0011_sync_state_stream/rollback.sql`:
   - Root-to-leaf locks (`public.users`, `public.sync_user_settings`, `public.sync_review_archives`, `public.sync_pending_states`) `IN ACCESS EXCLUSIVE MODE`.
   - Fail closed unless `pg_catalog.current_setting('kline.rollback_confirm', true) = 'ALLOW_DROP_POPULATED_SYNC_STATE'` when any of the 3 B tables is non-empty or any `users` row has non-zero B columns.
   - On confirmed populated rollback, subtract summed per-user B-path `payload_bytes` from `public.users.sync_payload_bytes` (`GREATEST(0, sync_payload_bytes - b_bytes)`), then drop the 3 B tables, `public.sync_state_seq`, and 3 `users` columns + constraints.
4. Create `0011_sync_state_stream/rehearse.sh` (default rehearsal + `--generate-snapshot`) and `README.md` (explicitly documenting destructive rollback client snapshot-replacement recovery contract: discard/reconcile local pre-rollback edits + reset `since_state_seq=0`/`cursor=null`/`version=0` + full replacement pull). Explicit rehearsal assertions:
   - Pinned `POST_0010_SHA="025e4fc804bb9b48259893098daf945affd6dc2c"` (`schema.sql`, `pilot_schema.sql`, `p6b`) passes `138 列 + 98 约束`;
   - Negative preflight rejections (missing 0010 baseline, already-applied 0011, drifted `users`);
   - Forward -> seed A+B rows + shared `sync_payload_bytes` -> unconfirmed rollback fails closed -> confirmed rollback reconciles `users.sync_payload_bytes` to exact A-only bytes and passes pinned `025e4fc8` P6b check;
   - Second forward -> verifies RW vs RO privileges using `has_table_privilege(..., 'INSERT')` (`t`/`f`) on the 3 B tables AND `has_sequence_privilege(..., 'USAGE')` / `has_sequence_privilege(..., 'SELECT')` (`t`/`f`) on `public.sync_state_seq`;
   - Clean `0010->0011` migrated DB matches fresh `schema.sql` 17-table + 5-sequence catalog fingerprint byte-for-byte + `business_catalog_fingerprint.txt` + `CANONICAL_BUSINESS_CATALOG_SHA256` -> `pilot_init.sh` `kline_pilot_app` DML & sequence grants verified.
5. Mirror exact 0011 DDL into `backend/sql/schema.sql`, and add DML/sequence grants for the 3 B tables + `public.sync_state_seq` in `backend/sql/pilot_init.sh`.
6. Pin ALL 6 historical inputs in `0010_sync_settled_stream/rehearse.sh` to `POST_0010_SHA="025e4fc804bb9b48259893098daf945affd6dc2c"` via `git show` into `${TMP_DIR}` (`schema.sql`, `p6b-schema-shape-check.sql`, `pilot_init.sh`, `pilot_schema.sql`, `qmt_pilot_db.py`, `business_catalog_fingerprint.txt`), and modify BOTH `load_catalog_fp_sql()` and `load_canonical_catalog_sha()` (`0010/rehearse.sh:121-137`) to prepend `${TMP_DIR}` instead of checkout `backend/` so historical checks import `${TMP_DIR}/qmt_pilot_db.py` directly; keep pre-0010 rollback on `649d7efc89defc43f0b10eea3e38976e5955e3d7`.
7. Run `PYTHONPATH=backend pytest backend/tests/test_schema.py -k "not p6b"` (Green) and `./backend/sql/migrations/0010_sync_settled_stream/rehearse.sh` (`PASS`).

---

## Task 2 (Slice 2): Golden Fixture, Swift-Fidelity B-Path Models & Unit Tests

### Files
- Create:
  - `backend/tests/fixtures/sync_state_v1.json` (`contractVersion: "1.24"`)
  - `backend/app/sync_state_models.py`
  - `backend/tests/test_sync_state_models.py`

### Steps
1. Write failing unit tests (`backend/tests/test_sync_state_models.py`), run `pytest` -> confirm Red:
   - Strict raw JSON scanner (`NaN`/`Infinity`, `1e309`, lone UTF-16 surrogates, decoded `U+0000`, trailing garbage, Int64 bounds `[-2**63, 2**63-1]`, escaped & Unicode NFC duplicate keys `é` vs `e\u0301`, `-0.0 -> 0.0`).
   - `_validate_lossy_drawing_array_raw`: `anchors: []`, `period: ""`, explicit `null` optional fields, arbitrary string `id` (`"g1"`, `"legacy-idx-0"`, UUID), unknown future `toolType` order & verbatim preservation without re-serialization, rejecting `{}` / empty or missing `toolType` / invalid known fields.
   - `unknownTopLevel`: empty escaped key `""`, escaped spelling `\u0066uture`, NFC duplicate / reserved key rejection, strict `rawValue` scanning, element order preservation.
   - Exact Swift DTO shapes: `DrawdownAccumulator` (`peakCapital >= 0`, `maxDrawdown >= 0`), `CandleGlyphStyle` (19 cases), `SubChartBarStyle` (7 cases), `DrawingDefaultStyle`, `ChartIndicatorConfig` (`MainChartIndicatorStorage` without `selectedType`, 4 `SubChartSlotConfig` `{items: list[str]}`, `"none"` empty head), `SessionPeriodPaneState` (all 4 required fields incl. `singlePaneReturnSide`), `DrawingGlobalDefaults`, `PeriodPaneConfig`.
   - Canonical byte counting at `524,288` vs `524,289` and JSONB readback retypers (`PUT` / `GET` / `409` identical UTF-8 bytes).
2. Implement `backend/tests/fixtures/sync_state_v1.json` and `backend/app/sync_state_models.py`.
3. Run `PYTHONPATH=backend pytest backend/tests/test_sync_state_models.py` -> confirm Green.

---

## Task 3 (Slice 3): Config, Structured `SyncError`, B-Path Repo, A->B Cascade & Account Deletion

### Files
- Modify:
  - `backend/app/config.py`
  - `backend/.env.example`
  - `backend/tests/test_env_example_coverage.py`
  - `backend/app/sync_settled_models.py` (add `extra: Optional[dict[str, Any]] = None` on `SyncError` before B repo raises structured 409 payloads)
  - `backend/app/sync_settled_repo.py`
  - `backend/app/auth_repo.py`
- Create:
  - `backend/app/sync_state_repo.py`
  - `backend/tests/test_sync_state_repo.py`

### Steps
1. Write failing repository & config tests (`backend/tests/test_sync_state_repo.py` + `test_env_example_coverage.py` assertions), run `pytest` -> confirm Red:
   - Config bounds tests for `SYNC_STATE_MAX_ROW_BYTES` (`[65_536, 1_048_576]`), `SYNC_MAX_LIVE_REVIEW_ARCHIVES` (`[1, 1_000_000]`), `SYNC_MAX_TOTAL_REVIEW_ARCHIVES` (`[1, 5_000_000]`), `SYNC_CURSOR_HMAC_SECRET` optional override + deterministic JWT HMAC fallback.
   - Settled-precondition-before-CAS precedence (`settled_record_deleted`, `settled_record_not_found`, `epoch_not_found`, `epoch_not_active`, `stale_epoch_revision`) and structured `SyncError.extra` (`currentVersion`, `current`, `settledSeqWatermark`, `stateSeqWatermark`).
   - Exact state transitions for `settings`, `review_archives` (`absent(0)`, tombstoned `absent`, `live`, `tombstoned(v | v-1)` idempotency with zero `sync_state_seq` burn, reactivation `live += 1` / `total` unchanged), and `pending_states` (all 3 nullable cols cleared atomically).
   - Cross-user HMAC cursor rejection, stage/key tampering rejection (`422`), full multi-page traversal without gaps or duplicates through final `commitStateSeq`, `since_state_seq > watermark` no-rewind, partial `namespaces` (`latestStateSeq` global, `commitStateSeq: null`).
   - A->B cascade (`epoch_delete` hard-deletes archives + clears matching pending slots; `epoch_reset_empty` clears ONLY matching live `pending_training`; mid-batch later failure rolls back earlier A+B mutations and counters atomically in `InMemorySyncSettledRepository`) + two-tenant isolation + account delete cleanup.
2. Add config fields (`config.py`, `.env.example`, `test_env_example_coverage.py`) and `SyncError(..., extra=...)` (`sync_settled_models.py`).
3. Create `backend/app/sync_state_repo.py` (`SyncStateRepository`, `AsyncpgSyncStateRepository`, `InMemorySyncStateRepository`):
   - Share `auth_repo._lock` and unified `_MemUserSyncState` (via optional shared `settled_repo` reference + direct `auth_repo.attach_sync_state_repo` purge fallback) so CoW rollback, `purge_user_unlocked`, and counters stay single-source-of-truth in memory.
   - `AsyncpgSyncStateRepository.pull_state` executes inside `conn.transaction(isolation="repeatable_read")` with exact `(stage, state_seq, key)` resume predicate.
4. Extend `backend/app/sync_settled_repo.py`:
   - Add `sync_live_review_archives`, `sync_total_review_archives`, `state_seq_watermark` to `SyncUserCounters` and load all 11 columns in `push_ops`.
   - Update `_check_quotas` so EVERY call ALWAYS preserves the 3 B-path fields on `projected` and checks `sync_live_review_archives >= 0`, `sync_total_review_archives >= sync_live_review_archives`, `state_seq_watermark >= 0`.
   - Update `_pg_epoch_delete`, `_mem_epoch_delete`, `_pg_epoch_reset_empty`, `_mem_epoch_reset_empty`: inspect matching B rows first, check net A+B deltas via `_check_quotas` BEFORE allocating any sequence (`sync_settled_seq` or `sync_state_seq`) or clearing B rows, hard-delete matching archives (`epoch_delete` only), clear matching pending slots (`pending_training` + `pending_replay` on `epoch_delete`; live `pending_training` only on `epoch_reset_empty`), increment `version`, allocate `sync_state_seq`, advance `state_seq_watermark`, and persist once at batch commit.
5. Extend `backend/app/auth_repo.py` (`DELETE FROM public.sync_pending_states/sync_review_archives/sync_user_settings WHERE user_id = $1` under `users FOR UPDATE`, mirrored in `InMemoryAuthRepository`).
6. Run `PYTHONPATH=backend pytest backend/tests/test_env_example_coverage.py backend/tests/test_sync_settled_models.py backend/tests/test_auth_unit.py backend/tests/test_sync_state_repo.py` -> confirm Green.

---

## Task 4 (Slice 4): B-Path Routes, `main.py`, OpenAPI `1.9` & Route Tests

### Files
- Create:
  - `backend/app/sync_state_routes.py`
  - `backend/tests/test_sync_state_routes.py`
- Modify:
  - `backend/app/main.py`
  - `backend/openapi.yaml`
  - `backend/tests/test_openapi.py`
  - `backend/tests/test_health.py`
  - `backend/tests/test_api_routes_hardening.py`

### Steps
1. Write failing route & OpenAPI `1.9` tests in `backend/tests/test_sync_state_routes.py`, `test_openapi.py`, `test_health.py`, `test_api_routes_hardening.py` (`"1.8" -> "1.9"` + B-path routes/errors/422-before-409/`legacy_compat`/`413`/`409` body structure), run `pytest` -> confirm Red.
2. Create `backend/app/sync_state_routes.py` (`GET /sync/state`, `PUT /sync/state/settings`, `PUT /sync/state/review-archives/{archive_id}`, `PUT /sync/state/pending/{slot}`), reading raw body bytes via `await request.body()`, validating `422` params & cursor before watermark `409`, rejecting `legacy_compat` via `_require_managed_user`, enforcing row canonical byte limit (`413`).
3. Update `backend/app/main.py`: `version="1.9"`, check `0011` tables + `public.sync_state_seq` in `lifespan`, serialize `SyncError.extra` fields cleanly in `sync_exception_handler`, wire `sync_state_routes` + PG/InMemory repos.
4. Update `backend/openapi.yaml` (`"1.8" -> "1.9"`): add B-path endpoints, `SyncQuotaExceededErrorResponse` (`enum: [sync_quota_exceeded]`, `additionalProperties: false`), and disjoint `409` schemas (`SyncStateSnapshotExpiredResponse`, `SyncStateSettingsConflictResponse`, `SyncStateArchiveConflictResponse`, `SyncStatePendingConflictResponse`).
5. Run `PYTHONPATH=backend pytest backend/tests/test_openapi.py backend/tests/test_health.py backend/tests/test_api_routes_hardening.py backend/tests/test_sync_state_routes.py` -> confirm Green.

---

## Task 5 (Slice 5): PG Integration Suites, Snapshot Chain, CI Workflow & M0.1 Sync

### Files
- Create:
  - `backend/tests/sync_state_pg_integration.py`
- Modify:
  - `backend/tests/sync_settled_pg_integration.py` (upgrade `_temp_pg_db` `fresh` grants + `migrated` `0009 -> 0010 -> 0011`)
  - `backend/tests/apple_auth_pg_integration.py` (upgrade L1200-1230 `migrated` chain `0009 -> 0010 -> 0011` so restricted-role account delete succeeds)
  - `backend/qmt_pilot_db.py` (`CONTRACT_VERSION = "1.24"`, 19 required / 18 reset tables, 17 app tables + 5 sequences in fingerprint SQL, reset `sync_state_seq`)
  - `backend/tests/fixtures/business_catalog_fingerprint.txt`
  - `docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql`
  - `backend/publish_manifest.py`
  - `.github/workflows/schema-smoke.yml`
  - `docs/governance/m01-schema-versioning-contract.md`
  - `kline_trainer_modules_v1.4.md`
  - `backend/tests/fixtures/sync_settled_v1.json`
  - `backend/tests/test_schema.py` (HEAD P6b md5/column/constraint counts matching newly generated `2026-08-24-qmt-nas-p6b-schema-shape-check.sql`)
  - `backend/tests/test_frozen_contract_texts.py`
  - `backend/tests/test_qmt_pilot_db.py`
  - `backend/tests/test_publish_bundle.py`
  - Strictly the 7 authorized iOS files (`"1.23" -> "1.24"`, `0010_sync_settled_stream -> 0011_sync_state_stream`):
    1. `ios/Contracts/Sources/KlineTrainerContracts/Models/Models.swift`
    2. `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/CycleFibTimeRulerIntegrationTests.swift`
    3. `ios/Contracts/Tests/KlineTrainerContractsTests/ModelsTests.swift`
    4. `ios/Contracts/Tests/KlineTrainerContractsTests/Render/RenderStateBuilderTests.swift`
    5. `ios/Contracts/Tests/KlineTrainerPersistenceTests/GoldenWavePersistenceRoundtripTests.swift`
    6. `ios/Contracts/Tests/KlineTrainerPersistenceTests/M01MatrixSyncGuardTests.swift`
    7. `ios/Contracts/Tests/KlineTrainerPersistenceTests/PolylinePersistenceRoundtripTests.swift`

### Steps
1. Write `backend/tests/sync_state_pg_integration.py` + upgrade `sync_settled_pg_integration.py` & `apple_auth_pg_integration.py` BEFORE updating snapshot constants/CI workflow:
   - Assert exact PG `int(server_version_num) == 150012` (15.12 check);
   - Concurrent B-path `409` races returning authoritative latest snapshot + `version`;
   - `LossyDrawingArray` + `ReviewArchiveWrapper` (`unknownTopLevel` escaped keys, Unicode NFC duplicates, `DrawingID`) PG roundtrip + canonical byte equality across `PUT`/`GET`/`409` at exact `524,288` bytes + `524,289`-byte `413` (with quota headroom, zero row/counter/seq mutation) + `U+0000` / `1e309` -> `422`;
   - Idempotent clears (`absent(0)`, tombstoned absent, `cleared(v | v-1)` with zero `sync_state_seq` burn) + reactivation;
   - A->B cascade (`_pg_epoch_delete` & `_pg_epoch_reset_empty`) + batch rollback isolation + two-tenant isolation + `DELETE /auth/account`;
   - `GET /sync/state` under controlled concurrent writer (`REPEATABLE READ` page-1 consistency vs page-2+ `409 snapshot_expired`), `422` before `409`, `since_state_seq > watermark` no-rewind, partial `namespaces` global `latestStateSeq` + `commitStateSeq: null`;
   - Populated `reset_pilot_db_conn` clearing all 3 B tables and restoring `sync_state_seq` to `(last_value=1, is_called=false)`.
2. Update `backend/qmt_pilot_db.py`, run `./backend/sql/migrations/0011_sync_state_stream/rehearse.sh --generate-snapshot`, update `business_catalog_fingerprint.txt`, `CANONICAL_BUSINESS_CATALOG_SHA256`, `docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql`, `backend/publish_manifest.py`, and `backend/tests/test_schema.py` HEAD P6b counts.
3. Update `.github/workflows/schema-smoke.yml`:
   - Pin `postgres:15.12` on `postgres-runtime-smoke` as well;
   - Update fresh deploy assertions (`schema-smoke.yml:80-90`) to new HEAD P6b `P6B GATE PASS`, 17-table allowlist (`sync_user_settings`, `sync_review_archives`, `sync_pending_states`), and BOTH `public.sync_settled_seq` and `public.sync_state_seq`;
   - Pin historical `P6B_10_FWD`/`P6B_10_NEW` (`025e4fc804bb9b48259893098daf945affd6dc2c`, `138 列 + 98 约束`), add `kt_mig_0011_rehearsal`, and run `sync_state_pg_integration.py` (0-skip) in `auth-core-pg-integration`.
4. Sync `m01-schema-versioning-contract.md`, `kline_trainer_modules_v1.4.md`, backend contract/pilot/publish tests, and strictly the 7 authorized iOS files.
5. Run `PYTHONPATH=backend pytest backend/tests/test_schema.py backend/tests/test_qmt_pilot_db.py backend/tests/test_frozen_contract_texts.py backend/tests/test_publish_bundle.py` -> confirm Green.

---

## Task 6 (Slice 6): Full Cross-Platform Verification, Scope Audit, L3 Pre-PR Review & PR

1. Run macOS backend unit suite: `PYTHONPATH=backend pytest backend/tests` (all unit suites pass cleanly; Linux-only `flock` skip cases in `test_nas_expose_watchdog_flock.py:603+` run unskipped in Linux CI without editing unrelated ops tests).
2. Run Swift contracts suite on macOS: `swift test --package-path ios/Contracts`.
3. Run PostgreSQL 15.12 migration rehearsals:
   - `./backend/sql/migrations/0010_sync_settled_stream/rehearse.sh`
   - `./backend/sql/migrations/0011_sync_state_stream/rehearse.sh`
4. Start disposable `postgres:15.12` container locally (`SHOW server_version_num;` strictly `== 150012`) with `AUTH_TEST_DATABASE_URL="postgresql://postgres:<pw>@127.0.0.1:<port>/<db>"`, apply `schema.sql`, and execute ALL 4 PG integration suites per-suite with `--junitxml` + Python XML 0-skip/0-fail/`tests > 0` gate matching `.github/workflows/schema-smoke.yml:844-914`:
   - `auth_core_pg_integration.py`
   - `apple_auth_pg_integration.py`
   - `sync_settled_pg_integration.py`
   - `sync_state_pg_integration.py`
5. Verify `git diff --name-only origin/main...HEAD` obeys explicit non-goals & exact 7-file iOS boundary.
6. Run independent L3 Flagship Pre-PR review via `omp` (`openai-codex/gpt-6.2-sol`) against final branch diff until `VERDICT: PASS`.
7. Push `feat/wp-b4-sync-state-stream` and create PR with WP-B5 deployment warning, L3 review record tied to final commit SHA, and non-programmer Chinese acceptance checklist.
