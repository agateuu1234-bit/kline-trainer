# WP-B3 Implementation Plan: Cross-Device Sync A-Path (`0010_sync_settled_stream`)

> **Authoritative Spec**: [2026-12-15-wp-b3-sync-settled-stream-design.md](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/轨道2/docs/superpowers/specs/2026-12-15-wp-b3-sync-settled-stream-design.md) (`Draft v8` — L3 `PASS`)  
> **Branch**: `feat/wp-b3-sync-settled-stream` (base `origin/main` `649d7efc89defc43f0b10eea3e38976e5955e3d7`)  
> **Work Class / Tier**: `W3 — Full` / `L3 — Flagship`  
> **Target Contracts**: `CONTRACT_VERSION = "1.23"` | `PG Migration = 0010_sync_settled_stream` | `OpenAPI info.version = "1.8"`

---

## Hard Scope Boundaries (Non-Negotiable)
1. **Single Focused Subsystem**: Cross-Device Sync A-Path (`sync_training_epochs`, `sync_training_records`, `sync_trade_operations`, `sync_deleted_identities`, `sync_settled_seq`, `users` A-path quota/watermark columns, `/sync/settled/{push,pull}`, 2 MiB `/sync/*` ASGI body limit, `DELETE /auth/account` cascade).
2. **Forbidden Files & Symbols**:
   - **NO** B-Path tables/columns/endpoints (`sync_user_settings`, `sync_review_archives`, `sync_pending_states`, `sync_state_seq`, `state_seq_watermark`, `WP-B4`).
   - **NEVER** edit `backend/docker-compose.prod.yml`, `backend/DEPLOY_CLOUD.md`, `docs/runbooks/2026-08-24-qmt-nas-deployment.md`, or prod/NAS ops sections (`WP-B5`).
   - **NEVER** edit `.github/scripts/catalyst-*-baseline.txt`, `project.pbxproj`, or any iOS UI/rendering/drawing/engine/persistence logic; on `ios/`, edit **ONLY** the 7 fixed M0.1 Solution B files in **Task 2**, restricted strictly to version/migration literals (`"1.22" -> "1.23"`, `0009 -> 0010`) and matching test descriptions.
3. **TDD Order & Zero-Skip Rules**: Each implementation slice starts with focused failing tests/structural assertions before writing production code, verifies expected red failure, implements the minimal spec-compliant change, and verifies green pass with 0 skips. CI workflow changes (`.github/workflows/schema-smoke.yml`) are applied only once all referenced tests and scripts exist and pass locally.

---

## Task 1: TDD Red Tests + Migration `0010_sync_settled_stream`, Snapshot Chain & `0009` Pinning
**Goal**: Write structural red assertions first, then implement `0010_sync_settled_stream` (strictly 4 tables + 1 standalone sequence + 8 `public.users` cols & 2 exact checks), sync the snapshot chain (`schema.sql`, `pilot_init.sh`, `qmt_pilot_db.py`, `publish_manifest.py`, P6b SQL, catalog fingerprint), and pin ALL post-`0009` comparison assets (SQL, schema, fixture, and Python module loaders) to `649d7efc`.

### Step 1.1 (Red Tests First)
- Modify `backend/tests/test_migrations.py`, `backend/tests/test_schema.py`, `backend/tests/test_qmt_pilot_db.py`:
  - Add failing AST/structural assertions for `0010_sync_settled_stream/{forward.sql,rollback.sql,rehearse.sh,README.md}`:
    - Exact 4 `CREATE TABLE` (`sync_training_epochs`, `sync_training_records`, `sync_trade_operations`, `sync_deleted_identities`), 1 standalone `CREATE SEQUENCE public.sync_settled_seq`, zero `IF NOT EXISTS` / `IF EXISTS`.
    - Exact `users` check constraint names **`ck_users_sync_settled_nonneg`** and **`ck_users_sync_epochs_total_ge_live`**.
    - Transactional `BEGIN ... COMMIT` in both `forward.sql` and `rollback.sql`.
    - Exact rollback lock order (`users -> sync_training_epochs -> sync_training_records -> sync_trade_operations -> sync_deleted_identities`), fail-closed token `ALLOW_DROP_POPULATED_SYNC_SETTLED`, leaf-to-root drops.
    - `0010/README.md` documents rollback recovery requiring client sync cursor rebootstrap from `since_seq = 0` when destructive rollback/re-forward restarts `sync_settled_seq = 1`.
    - `0009/rehearse.sh` loads BOTH `_BUSINESS_CATALOG_FINGERPRINT_SQL` and `CANONICAL_BUSINESS_CATALOG_SHA256` from `git show 649d7efc89defc43f0b10eea3e38976e5955e3d7:backend/qmt_pilot_db.py` (never working tree `qmt_pilot_db.py`) alongside `P6B_SQL`, `SCHEMA_SQL`, and `CATALOG_FIXTURE`.
  - Add assertions for `qmt_pilot_db.py`: `CONTRACT_VERSION == "1.23"`, `16` `PILOT_REQUIRED_TABLES`, `PILOT_RESET_TABLES` preserves all `11` existing tables (`pilot_meta` and nonexistent `pilot_locks` excluded; `stocks` & `pilot_stock_source` kept!) plus all `4` `sync_*` tables (`15` total).
  - Run targeted pytest to confirm red failure before creating `0010` artifacts.

### Step 1.2 (Create `0010_sync_settled_stream` & Update Schema / Pilot Chain)
- Create:
  - `backend/sql/migrations/0010_sync_settled_stream/forward.sql`
  - `backend/sql/migrations/0010_sync_settled_stream/rollback.sql`
  - `backend/sql/migrations/0010_sync_settled_stream/rehearse.sh` (`chmod +x`)
  - `backend/sql/migrations/0010_sync_settled_stream/README.md`
- Exact `0010/forward.sql` requirements (`BEGIN; SET LOCAL search_path = pg_catalog, public; ... COMMIT;`):
  - Pre-check DO block BEFORE any DDL:
    - Fail closed if any of the 4 `public.sync_*` tables, `public.sync_settled_seq`, or 8 `public.users` sync columns already exists.
    - Require prerequisite `0009` tables (`users`, `refresh_tokens`, `user_identities`, `apple_auth_challenges`, `apple_revocation_outbox`, `user_training_sets`).
    - Acquire `LOCK TABLE public.users IN ACCESS EXCLUSIVE MODE;`.
    - Symmetric `EXCEPT` validation against `649d7efc` `public.users` catalog **including validity flags directly (never filtering invalid rows out)**:
      - 7 columns (`attname`, `format_type`, `attnotnull`, `pg_get_expr`),
      - 7 constraints (`conname`, `pg_get_constraintdef`, **`convalidated = true`** compared directly against expected `true`),
      - 2 indexes (`relname`, `pg_get_indexdef`, **`indisvalid AND indisready = true`** compared directly against expected `true`), ensuring any extra `NOT VALID` constraint or unusable index fails preflight.
  - `ALTER TABLE public.users` add 8 `BIGINT NOT NULL DEFAULT 0` columns + `CONSTRAINT ck_users_sync_settled_nonneg` + `CONSTRAINT ck_users_sync_epochs_total_ge_live`.
  - `CREATE SEQUENCE public.sync_settled_seq AS BIGINT START WITH 1 INCREMENT BY 1 NO MINVALUE NO MAXVALUE CACHE 1;`.
  - Create strictly 4 `public.*` tables (`sync_training_epochs`, `sync_training_records`, `sync_trade_operations`, `sync_deleted_identities`) matching Spec §2.3 bit-for-bit.
  - Least-privilege grant propagation DO block: non-superuser/non-owner roles holding `SELECT, INSERT, UPDATE, DELETE` on BOTH `public.users` AND `public.refresh_tokens` receive `SELECT, INSERT, UPDATE, DELETE` on all 4 `public.sync_*` tables + `USAGE, SELECT` on `SEQUENCE public.sync_settled_seq`.
- Exact `0010/rollback.sql` requirements (`BEGIN; SET LOCAL search_path = pg_catalog, public; ... COMMIT;`):
  - Lock `users -> sync_training_epochs -> sync_training_records -> sync_trade_operations -> sync_deleted_identities` (`ACCESS EXCLUSIVE MODE`).
  - Fail closed unless all 4 sync tables are empty AND every `public.users` row has `0` across all 8 sync columns/watermark, UNLESS `current_setting('kline.rollback_confirm', true) = 'ALLOW_DROP_POPULATED_SYNC_SETTLED'`.
  - Drop leaf-to-root without `IF EXISTS`, `DROP SEQUENCE public.sync_settled_seq`, drop 2 constraints + 8 columns on `public.users`.
- Exact `0010/rehearse.sh` requirements (local Docker PG 15.12, `--generate-snapshot` supported, `${VAR}` braces before CJK):
  - Rehearse `0009` baseline -> `0010/forward.sql`.
  - Rehearse preflight rejection of an extra `NOT VALID` constraint and an invalid/unusable index on `public.users`.
  - Rehearse populated refusal on populated sync table rows AND **counters-only refusal** (empty sync tables, non-zero `public.users.sync_payload_bytes` / `settled_seq_watermark`), then confirmed rollback with `ALLOW_DROP_POPULATED_SYNC_SETTLED`, then verify rollback returns to `649d7efc` P6b shape, then re-run `0010/forward.sql` and compare fresh `schema.sql` vs migrated catalog byte-for-byte.
- Exact `pilot_init.sh`, `qmt_pilot_db.py`, `schema.sql`, `publish_manifest.py` updates:
  - `backend/sql/schema.sql`: mirror `0010` DDL + constraints + sequence.
  - `backend/sql/pilot_init.sh`: grant `SELECT, INSERT, UPDATE, DELETE` on the 4 `public.sync_*` tables and `USAGE, SELECT` on `SEQUENCE public.sync_settled_seq` to `kline_pilot_app`.
  - `backend/qmt_pilot_db.py`:
    - `CONTRACT_VERSION = "1.23"`
    - `PILOT_REQUIRED_TABLES`: `16` (`14` app + `pilot_meta`, `pilot_stock_source`).
    - `PILOT_RESET_TABLES`: keep ALL `11` existing tables (`users`, `refresh_tokens`, `user_identities`, `apple_auth_challenges`, `apple_revocation_outbox`, `user_training_sets`, `training_sets`, `stocks`, `klines`, `stock_coverage`, `pilot_stock_source`) and add strictly the `4` new sync tables (`sync_deleted_identities`, `sync_trade_operations`, `sync_training_records`, `sync_training_epochs`) — NO `pilot_locks`, NO `pilot_meta`!
    - `reset_pilot_db_conn`: add `ALTER SEQUENCE public.sync_settled_seq RESTART WITH 1;` alongside existing `TRUNCATE ONLY` statement (preserving `pilot_meta`).
    - `_BUSINESS_CATALOG_FINGERPRINT_SQL`: add the 4 `public.sync_*` tables to `WITH t(oid)` array AND include `OR sc.oid = to_regclass('public.sync_settled_seq')`.
  - `backend/publish_manifest.py`: update any contract version constant if needed.
- Run `./backend/sql/migrations/0010_sync_settled_stream/rehearse.sh --generate-snapshot` to regenerate:
  - `backend/tests/fixtures/business_catalog_fingerprint.txt`
  - `docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql` (note the exact new `P6b GATE PASS: <cols> 列 + <cons> 约束` and total item count!)
  - `CANONICAL_BUSINESS_CATALOG_SHA256` in `backend/qmt_pilot_db.py`.
- Pin `backend/sql/migrations/0009_apple_auth_and_outbox/rehearse.sh` to `649d7efc89defc43f0b10eea3e38976e5955e3d7` across **ALL 5 assets**: `P6B_SQL`, `SCHEMA_SQL`, `CATALOG_FIXTURE`, AND both Python loaders (`load_catalog_fp_sql`, `load_canonical_catalog_sha`) reading from `git show 649d7efc89defc43f0b10eea3e38976e5955e3d7:backend/qmt_pilot_db.py`.

### Verification
- `./backend/sql/migrations/0009_apple_auth_and_outbox/rehearse.sh` exits `0`.
- `./backend/sql/migrations/0010_sync_settled_stream/rehearse.sh` exits `0`.
- `cd backend && ../.venv/bin/python -m pytest tests/test_migrations.py tests/test_schema.py tests/test_qmt_pilot_db.py -q` passes 100%.

---

## Task 2: M0.1 Solution B Sync (`"1.22" -> "1.23"`, `0009 -> 0010`)
**Goal**: Update frozen governance texts, backend contract guards, and strictly ONLY the 7 allowlisted iOS files.

### Files
- Modify:
  - `backend/tests/test_frozen_contract_texts.py` (update `EXPECTED_CONTRACT_VERSION = "1.23"`, `0010_sync_settled_stream`, confirm red before doc/iOS updates)
  - `backend/tests/test_publish_bundle.py` (if needed)
  - `docs/governance/m01-schema-versioning-contract.md` (matrix `"1.22" -> "1.23"`, `0009 -> 0010`, append `WP-B3` bump record)
  - `kline_trainer_modules_v1.4.md` (version matrix header -> `"1.23"` / `0010_sync_settled_stream`)
  - Strictly ONLY the **7 allowlisted iOS Solution B files** (ONLY version/migration string literals & matching test descriptions; NO logic, UI, rendering, Catalyst baseline, or `project.pbxproj` edits):
    1. `ios/Contracts/Sources/KlineTrainerContracts/Models/Models.swift`
    2. `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/CycleFibTimeRulerIntegrationTests.swift`
    3. `ios/Contracts/Tests/KlineTrainerContractsTests/ModelsTests.swift`
    4. `ios/Contracts/Tests/KlineTrainerContractsTests/Render/RenderStateBuilderTests.swift`
    5. `ios/Contracts/Tests/KlineTrainerPersistenceTests/GoldenWavePersistenceRoundtripTests.swift`
    6. `ios/Contracts/Tests/KlineTrainerPersistenceTests/M01MatrixSyncGuardTests.swift` (`"1.22" -> "1.23"`, `0009_apple_auth_and_outbox -> 0010_sync_settled_stream`)
    7. `ios/Contracts/Tests/KlineTrainerPersistenceTests/PolylinePersistenceRoundtripTests.swift`

### Verification
- `cd backend && ../.venv/bin/python -m pytest tests/test_frozen_contract_texts.py tests/test_publish_bundle.py -q`
- `cd ios/Contracts && swift test --scratch-path /tmp/kt-swift-build` (verify clean pass, remove `/tmp/kt-swift-build`, assert zero `.build/` inside repo).

---

## Task 3: Config, Golden Fixture & Strict DTO / UAX #29 / Quote / Fold Validation (`sync_settled_models.py`)
**Goal**: Add TDD red unit tests first, then implement `SYNC_*` settings, golden fixture, version-pinned UAX #29 grapheme segmenter, `TradeCalculator` quote arithmetic, JSONB readback retyping, and binary64-exact `ReviewLedger` fold with full finiteness guards.

### Files
- Modify:
  - `backend/app/config.py` (add `sync_max_ops_per_push=200` `>= 1`, `sync_max_ops_per_record=2000` `>= 1`, `sync_max_pull_limit=500` **`1 <= x <= 500`**, `sync_max_pull_trade_ops=5000` `>= 1`, `sync_max_payload_bytes=32*1024*1024`, `sync_max_live_epochs=1000`, `sync_max_live_records=20000`, `sync_max_live_trade_ops=200000`)
  - `backend/.env.example` (document all 8 `SYNC_*` env vars)
  - `backend/tests/test_env_example_coverage.py` (add all 8 `SYNC_*` keys to `ENV_FILE_KEYS`)
- Create:
  - `backend/app/uax29_grapheme.py` (version-pinned Unicode 16.0 UAX #29 extended grapheme cluster segmenter in pure Python, zero third-party deps)
  - `backend/tests/fixtures/sync_settled_v1.json` (epoch/record/op vectors covering negative `maxDrawdown`, `-0.0` normalization, exponent float `1e20`, signed sell proceeds, `minCommission=5` vs `notional=1e7`, emoji/Indic/Tamil-virama UAX #29 vectors, large-loss `2^40 -> 0.9995 -> 0.99951171875` consecutive settlements)
  - `backend/app/sync_settled_models.py`
  - `backend/tests/test_sync_settled.py` (red tests written BEFORE implementing `uax29_grapheme.py` and `sync_settled_models.py`)

### Exact Rules Implemented
1. **Strict Parsing**: `ConfigDict(extra="forbid")`, reject `bool` on numeric fields, reject non-finite floats, recursively normalize `-0.0 -> 0.0`, canonical lowercase UUID regex `^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$`.
2. **Version-Pinned UAX #29 Extended Grapheme Segmenter (`uax29_grapheme.py`)**:
   - Uses pinned Unicode 16.0 `Grapheme_Cluster_Break` properties (`CR`, `LF`, `Control`, `Extend`, `ZWJ`, `SpacingMark`, `Regional_Indicator`, `Prepend`, `L`/`V`/`T`/`LV`/`LVT`), `Extended_Pictographic`, and explicit **Unicode 16.0 `InCB=Linker`, `InCB=Consonant`, AND `InCB=Extend`** tables (specifically distinguishing true `InCB=Linker` viramas such as Devanagari `U+094D` from `U+0BCD` TAMIL SIGN VIRAMA which is `InCB=Extend`, and excluding `U+200C` ZWNJ which has `GCB=Extend` yet `InCB=None` per Unicode 16.0 `DerivedCoreProperties.txt` so `InCB=Extend` never includes `U+200C`).
   - Red/Green unit tests run official Unicode 16.0 `GraphemeBreakTest` regression vectors plus explicit assertions: `"क्ष" = 1`, `"त्र" = 1`, `"👍🏽" = 1`, `"👩‍👩‍👧‍👦" = 1`, `"🇨🇳" = 1`, `"e\u0301" = 1`, `"한글" = 2`, `"क\u0BCDक" = 2` (Tamil virama `InCB=Extend` negative test), and **`"क\u094D\u200Cक" = 2`** (ZWNJ interrupts conjunct).
3. **Metadata Pipeline** (`customName`, `note`, shared across `epoch_create`, `epoch_update`, `epoch_reset_empty`): trim leading/trailing Unicode whitespace & newlines (`empty -> null`) -> normalize `\r\n` & `\r` -> `\n` -> reject `[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]` -> check UAX #29 grapheme count (`<= 30` / `<= 120`) and UTF-8 bytes (`<= 512` / `<= 2048`).
4. **JSONB Readback Retyping & Canonical Bytes**: `retype_epoch_payload_from_jsonb` / `retype_record_payload_from_jsonb` / `retype_trade_op_payload_from_jsonb` explicitly coerce declared `int` vs `float` fields (incl. `1e20` exponent tokens and `-0.0 -> 0.0`) before canonical JSON serialization (`compute_canonical_bytes`) and `op_digest` (`SHA-256`).
5. **Quote Arithmetic & Binary64 Fold — Full Spec §3.3 & §4.2.6 Binding (`verify_record_and_fold`)**:
   - **Exact locked `record_create` execution order (Spec §4.2.6)**: under the transaction lock (`users FOR UPDATE` / `auth_repo._lock`), execute strictly in this sequence: (1) tombstone check (`epoch`, `record`, all `trade_operation`s -> `409 identity_tombstoned`) -> (2) exact idempotent-retry check (`(user_id, record_id)` exists with canonical record + sorted ops -> returns `idempotent` **BEFORE checking current balance or calling the fold!**; mismatched payload -> `409 record_id_conflict`) -> (3) parent `'active'` (`409 epoch_archived`) & `epoch.revision == epoch_revision` (`409 stale_epoch_revision`) check -> (4) `verify_record_and_fold(epoch.current_capital, record, trade_operations)` initialized from **`canonical_opening = epoch.current_capital` of the locked persisted epoch row** (NEVER from `record.totalCapital`) -> (5) allocate 1 `sync_seq` -> (6) atomic writes (`INSERT` record + trade ops with `sync_seq = seq`, **`UPDATE sync_training_epochs SET current_capital = returned_capital, last_record_id = record_id, sync_seq = seq, updated_at = NOW()`** where `returned_capital = max(0.0, float(canonical_opening) + float(record.profit))`, update `users` quota counters & watermark).
   - **Pre-fold checks**: `len(trade_operations) <= settings.sync_max_ops_per_record`, contiguous `op_index = 0..N-1`, distinct `op_id`s, `buyCount`/`sellCount` match exact operation counts; require **`canonical_opening > 0.0`** (else `SyncError(409, "zero_opening_capital")`) and **`abs(record.totalCapital - canonical_opening) <= 1e-6`** (else `SyncError(409, "capital_chain_conflict")`).
   - **Sort strictly in `(globalTick, op_index)` order BEFORE folding** (`ReviewLedger.swift`, explicitly tested with an out-of-index-order settlement where an earlier-tick `buy` has `op_index=1` and later-tick `sell` has `op_index=0`), initializing `cash = canonical_opening, shares = 0, average_cost = 0.0, total_invested = 0.0`.
   - `quote_tol(expected) = max(1e-6, 1e-12 * abs(expected))`
   - For every op: require `notional = op.price * op.shares` finite `> 0.0`, `expected_commission = max(5.0, notional * feeSnapshot.commissionRate) if minCommissionEnabled else notional * feeSnapshot.commissionRate` finite `>= 0.0`.
   - `buy`: **`op.shares % 100 == 0`**, `op.stampDuty == 0.0`, `abs(op.commission - expected_commission) <= quote_tol(expected_commission)`, **if `minCommissionEnabled` assert `op.commission >= 5.0 - 1e-9`**, `expected_total_cost = notional + expected_commission` finite `> 0.0`, `abs(op.totalCost - expected_total_cost) <= max(1e-6, 1e-12 * max(abs(notional), abs(expected_commission), abs(expected_total_cost)))`. Advance fold with canonical `expected_total_cost` enforcing intermediate guards: **`op.shares <= INT64_MAX - shares`**, **`math.isfinite(total_invested + expected_total_cost)`**, **`new_cash = cash - expected_total_cost >= -1e-6`** finite; update `shares += op.shares`, `total_invested += expected_total_cost`, `average_cost = total_invested / shares`, `cash = new_cash`, and check **`PositionManager.invariantsHold(shares, average_cost, total_invested)`**.
   - `sell`: `op.shares <= shares`, `op.shares == shares or op.shares % 100 == 0`, `expected_stamp = notional * 0.0005` finite `>= 0.0`, `abs(op.commission - expected_commission) <= quote_tol(expected_commission)`, **if `minCommissionEnabled` assert `op.commission >= 5.0 - 1e-9`**, `abs(op.stampDuty - expected_stamp) <= quote_tol(expected_stamp)`, **`expected_proceeds = notional - expected_commission - expected_stamp`** (finite, signed allowed), **`abs(op.totalCost - expected_proceeds) <= max(1e-6, 1e-12 * max(abs(notional), abs(expected_commission), abs(expected_stamp), abs(expected_proceeds)))`**. Advance fold with canonical `expected_proceeds`: compute **`new_cash = cash + expected_proceeds`**, **immediately require `math.isfinite(new_cash) and new_cash >= 0.0` after EVERY individual sell** (`TradeCalculator.swift:124-125`), compute `remaining = shares - op.shares`, commit **`shares = remaining`**, **`cash = new_cash`**, update (`if remaining == 0: average_cost = 0.0; total_invested = 0.0` else `total_invested = average_cost * remaining`), and verify **`PositionManager.invariantsHold(shares, average_cost, total_invested)`**.
   - Terminal: `shares == 0`, `math.isfinite(cash) and cash >= 0.0`; compute `expected_profit = cash - canonical_opening`, `expected_return_rate = expected_profit / canonical_opening`; **FIRST require `math.isfinite(expected_profit) and math.isfinite(expected_return_rate) and math.isfinite(float(canonical_opening) + float(record.profit))`** (if overflow e.g. tiny positive opening + finite cash -> reject `422 validation_error`! Tested explicitly alongside `zero_opening_capital`, `capital_chain_conflict`, buy overflow, and out-of-index `(globalTick, op_index)` ordering); THEN check `abs(record.profit - expected_profit) <= max(1e-6, 1e-12 * max(abs(canonical_opening), abs(cash)))` and `abs(record.returnRate - expected_return_rate) <= 1e-6 * max(1.0, abs(expected_return_rate))`. Return `max(0.0, float(canonical_opening) + float(record.profit))`.
6. **Exact Pull DTOs (Matching Draft v8 §5)**:
   - `EpochItem`, `RecordItem`, `TradeOpItem` carry `payloadVersion: Literal[1]`.
   - **`DeletedIdentityItem` (`{ entity_type, entity_id, cascade_parent_epoch_id, sync_seq }`) and top-level `SettledPullResponse` DO NOT include `payloadVersion`** (strict Draft v8 §5 match).

### Verification
- `cd backend && ../.venv/bin/python -m pytest tests/test_env_example_coverage.py tests/test_sync_settled.py -q`

---

## Task 4: Synchronized In-Memory & PG Repositories (`sync_settled_repo.py`) + Account Cascade (`auth_repo.py`)
**Goal**: Write failing repository & race tests first, then implement `AsyncpgSyncSettledRepository` + `InMemorySyncSettledRepository` + `auth_repo.py` cascade sharing a single serialization boundary for `InMemory`, sequential retry-aware quotas, and provably complete bounded-key pull before hydration.

### Files
- Create:
  - `backend/app/sync_settled_repo.py`
- Modify:
  - `backend/app/auth_repo.py`:
    - Add `self._lock = threading.RLock()` and `self._sync_repo = None` to `InMemoryAuthRepository`; acquire `self._lock` in `delete_user_account_and_enqueue_apple_revocations` (alongside calling `self._sync_repo.purge_user_unlocked(user_id)` when attached) and in user lookup/mutation helpers.
    - In `AsyncpgAuthRepository.delete_user_account_and_enqueue_apple_revocations`: inside its existing locked transaction (`users FOR UPDATE`), delete leaf-to-root `sync_deleted_identities -> sync_trade_operations -> sync_training_records -> sync_training_epochs` with `WHERE user_id = $1` before `DELETE FROM public.users`.
  - `backend/tests/test_sync_settled.py` (extend with red repo + race + bounded pull tests first)

### Exact Invariants
1. **Single Synchronization Boundary (`InMemory`) & PG `FOR UPDATE` Serialization**:
   - When `InMemorySyncSettledRepository` is initialized with `auth_repo` (always bound in `main.py` and tests), BOTH `InMemorySyncSettledRepository` and `InMemoryAuthRepository.delete_user_account_and_enqueue_apple_revocations` acquire **`auth_repo._lock`** (`threading.RLock()`).
   - Inside `push_ops`: after acquiring `auth_repo._lock` (or in PG after `SELECT status, ... FROM public.users WHERE user_id = $1 FOR UPDATE`), **recheck `user is not None and user.status == 'active'`** INSIDE the locked section BEFORE mutating anything (`401 unauthorized` if deleted after route auth!).
   - Clone user sync tables/counters, execute ops sequentially on clone (failing later op rolls back entire clone; idempotent ops at quota perform `0` counter change), swap atomically ONLY if all ops succeed.
   - `record_create` executes strictly in the Task 3 §4.2.6 locked sequence (`tombstone check -> exact idempotent-retry check BEFORE fold -> parent active & epoch_revision check -> verify_record_and_fold(epoch.current_capital, ...) -> allocate sync_seq -> atomic writes persisting returned current_capital, last_record_id, sync_seq`) and is tested retrying an already-settled record even after a later settlement has changed `epoch.current_capital`.
   - Translate `is_db_unavailable_error` in PG repo cleanly to `SyncError(503, "service_unavailable")`.
2. **Exact Bounded Per-Index Key Selection Preserving Complete `sync_seq` Groups & Lookahead (`pull`)**:
   - Inside `REPEATABLE READ READ ONLY`: FIRST `SELECT status, settled_seq_watermark FROM public.users WHERE user_id = $1` (`401` if missing/inactive).
   - Fetch strictly **`key_limit = limit + 2`** (`<= 502`) lightweight `(sync_seq, entity_id)` candidate keys from EACH of the 3 indexed tables BEFORE any `JSONB` hydration:
     1. `sync_training_epochs`: `WHERE user_id = $1 AND deleted_at IS NULL AND sync_seq > $2 ORDER BY sync_seq ASC, epoch_id ASC LIMIT $key_limit` (uses `idx_sync_training_epochs_user_seq`),
     2. `sync_training_records`: `WHERE user_id = $1 AND sync_seq > $2 ORDER BY sync_seq ASC, record_id ASC LIMIT $key_limit` (uses `idx_sync_training_records_user_seq`),
     3. `sync_deleted_identities`: `WHERE user_id = $1 AND cascade_parent_epoch_id IS NULL AND deleted_seq > $2 ORDER BY deleted_seq ASC, entity_type ASC, entity_id ASC LIMIT $key_limit` (uses `idx_sync_deleted_identities_pull_seq`).
   - Whole-group & lookahead proof: every `sync_seq` is allocated sequentially by `public.sync_settled_seq`; because every surviving rollover (`archived old + new active`) or latest-settlement (`active parent + child record`) two-item pair contains the user's single live `'active'` epoch row (`uq_sync_training_epochs_single_active`), and that row carries only one current `sync_seq`, **at most ONE surviving two-item group exists per `REPEATABLE READ` snapshot** (all other groups contain at most `1` cursor item: `1` archived epoch, `1` earlier settled record, or `1` root tombstone). Therefore across ALL three indexed streams capped at `key_limit = limit + 2` (`>= 3`), EVERY `sync_seq` group reachable inside the `limit` cursor budget (even at `limit = 1`) is fetched 100% intact across all 3 queries while leaving at least one un-emitted lookahead row whenever further post-cutoff rows exist.
   - For ALL fetched candidate `record_id`s (**up to `key_limit = limit + 2`, i.e. `<= 502` IDs**), run 1 index-backed count query `SELECT record_id, COUNT(*) FROM public.sync_trade_operations WHERE user_id = $1 AND record_id = ANY($2::uuid[]) GROUP BY record_id` BEFORE hydrating ANY `JSONB` payloads!
   - Walk merged `sync_seq` groups in ascending order: emit 1st group whole (even `epoch_rollover`/`record_create` at `limit=1`, or 1st `record` exceeding `max_trade_ops`); stop before subsequent group exceeds `limit` cursor items OR `max_trade_ops`. Set `has_more = True` iff un-emitted `sync_seq` lookahead exists.
   - Hydrate `JSONB` ONLY for emitted cursor rows, their `trade_operations`, and O(1) closure rows (`<= len(records) + 2` items, `<= len(distinct_parent_epochs) + 4` PK lookups), applying `retype_*_from_jsonb` (`payloadVersion: 1`):
     - Parent closure: for each distinct `r.epoch_id` in `records[]` not already in `epochs[]`, look up `(user_id, r.epoch_id)` by PK and attach to `closure_epochs[]`.
     - Active retirement closure: inspect ALL `'active'` epochs across **BOTH `epochs[]` and `closure_epochs[]`**: if `active_epoch_id` was supplied and differs from that `'active'` epoch, run O(1) PK lookups `(user_id, active_epoch_id)` in `sync_training_epochs` (+ `sync_deleted_identities` if soft-deleted) and attach live `'archived'` row to `closure_epochs[]` OR `'epoch'` tombstone to `closure_deleted_identities[]`; if incoming active epoch's `supersedes_epoch_id` is not yet in `epochs[]`/`closure_epochs[]`/`deleted_identities[]`, attach its archived row or `'epoch'` tombstone via O(1) PK lookup.
     - Keep ALL `closure_*` items strictly excluded from `next_seq = page_max_seq if cursor_groups else since_seq`.
   - Required TDD tests (in `test_sync_settled.py` and PG-verified in `sync_settled_pg_integration.py`):
     - Sequential quota + idempotent retry at quota; partial-batch rollback on failing later op; deterministic push vs `delete_user_account` race returning `401` with 0 recreated rows.
     - `limit=1` rollover followed by another group; 1st record > `max_trade_ops` + next group held (`has_more=True`).
     - Paginated `limit=1` closure tests with **strictly distinct `active_epoch_id != supersedes_epoch_id`** covering BOTH arrival paths for incoming active epoch: (a) via `epochs[]` with archived `active_epoch_id` (`closure_epochs[]`) + tombstoned `supersedes_epoch_id` (`closure_deleted_identities[]`), AND (b) via `closure_epochs[]` ONLY (`record_create` while parent `sync_seq > page_max_seq`) with tombstoned `active_epoch_id` (`closure_deleted_identities[]`) + live archived `supersedes_epoch_id` (`closure_epochs[]`), asserting `next_seq == page_max_seq` even when closure rows carry newer `sync_seq`.
     - PG bounded-read test saturating **all three streams** with **`> limit + 2` eligible rows per stream** at the tested `limit` (e.g. `>= 510` archived epochs, `>= 510` records, AND `>= 510` root tombstones after `since_seq` at `limit = 500`), asserting per-stream key fetch cap `<= limit + 2` (`<= 502`), exact set equality between fetched record keys and pre-hydration `COUNT(*)` queried IDs, and confirming lookahead `JSONB` payloads are NOT hydrated.

### Verification
- `cd backend && ../.venv/bin/python -m pytest tests/test_sync_settled.py -q`

---

## Task 5: HTTP Routes, Complete Error/Cache Middleware, OpenAPI 1.8, PG Integration & CI Gate
**Goal**: Follow strict Red -> Green across HTTP handlers, FastAPI-free OpenAPI, PG 15.12 suites (updating `apple_auth_pg_integration.py` `0010` fixture too), and finally wire `.github/workflows/schema-smoke.yml`.

### Step 5.1 (Red Tests First: HTTP, Version & FastAPI-Free OpenAPI)
- Update `backend/tests/test_health.py:83` AND **`backend/tests/test_api_routes_hardening.py:951`** (`assert app.version == "1.8"`).
- Extend `backend/tests/test_sync_settled.py` with HTTP red tests covering:
  - Precedence `429 > 413 > 404/405 > 401/503 > 422 > 409`, 2 MiB `Content-Length` & chunked streaming `413`, mismatched `Content-Length` `422`, anonymous `legacy_compat` `401`, **`Cache-Control: no-store` AND `Pragma: no-cache` on ALL `/sync/*` responses (`200`, `401`, `404`, `405`, `409`, `413`, `422`, `429`, `500`, `503`)**, **post-auth DB outage translating to `503 {"error": "service_unavailable"}`** (not `500`), startup gate failing without `0010` tables/sequence, and HTTP `DELETE /auth/account` cascade.
- Update `backend/tests/test_openapi.py` (strictly **FastAPI-free**!):
  - Update version `"1.7" -> "1.8"`; replace `/sync` ban with exact 17 paths (`15 existing + /sync/settled/push + /sync/settled/pull`).
  - Assert `bearerAuth`, discriminated push operation `oneOf`, `EpochItem`/`RecordItem`/`TradeOpItem` carry `payloadVersion: 1` while `DeletedIdentityItem`/`SettledPullResponse` omit it, and `SyncErrorResponse` covers exact sync domain `409`/`401`/`413`/`422`/`429`/`503` enum codes.
- Run red pytest + isolated **`backend/requirements-dev.txt`** venv OpenAPI check and confirm expected failures.

### Step 5.2 (Implement Routes, ASGI Limit, Error/Cache Wiring, OpenAPI 1.8)
- Create `backend/app/sync_settled_routes.py` (`POST /sync/settled/push`, `GET /sync/settled/pull`, `_require_managed_user`, manual request/query validation after auth, `SyncError` exception type).
- Modify `backend/app/main.py`:
  - `version="1.8"`, `0010` lifespan schema gate (`4 sync_* tables + public.sync_settled_seq`), initialize `AsyncpgSyncSettledRepository(pool)` + bind `InMemorySyncSettledRepository` across ALL 3 composition points (`import`, no-DSN startup, teardown).
  - Add `SyncBodyLimitMiddleware` (`MAX_SYNC_BODY_BYTES = 2_097_152` on `/sync` & `/sync/*`, inside `rate_limit_middleware` alongside `AuthBodyLimitMiddleware`).
  - Generalize `_is_no_store_json_path(path)` across **`_with_auth_headers`, `http_exception_handler` (L220), AND `internal_exception_handler` (L248)**, PLUS ensure middleware sets `Cache-Control: no-store` and `Pragma: no-cache` on all `/sync/*` & `/auth/*` HTTP responses (`200 OK` included!) when not already set, and register `@app.exception_handler(SyncError)` preserving exact status codes (`409` domain codes, `503` DB outage).
  - Register `sync_settled_routes.router`.
- Update `backend/openapi.yaml` (`info.version: "1.8"`, strict OpenAPI 3.0.x discriminated schemas, `SyncErrorResponse`, zero vague `object | null`).
- Verify `pytest tests/` AND FastAPI-free `requirements-dev.txt` `test_openapi.py` pass 100%.

### Step 5.3 (PG 15.12 Integration Suites & CI `schema-smoke.yml`)
- Update `backend/tests/apple_auth_pg_integration.py:1176-1233`: after `0009/forward.sql`, also apply `0010_sync_settled_stream/forward.sql` as DB owner so restricted-role account deletion tests exercise post-`0010` grant propagation and cascade cleanly.
- Create `backend/tests/sync_settled_pg_integration.py` (0-skip live PG 15.12 tests):
  - Fresh `schema.sql` + `pilot_init.sh` vs `0009 -> 0010` migrated catalog equality; restricted non-superuser **`kline_pilot_app` runtime role exercised on BOTH fresh AND migrated DBs** (`push`, `pull`, `DELETE /auth/account`); populated `reset_pilot_db_conn` preserves `pilot_meta` and restarts `sync_settled_seq` at `1`.
  - Dual-tenant identical-UUID cascade delete isolation (`WHERE user_id = $1`), concurrent push/rollover/delete under `users FOR UPDATE`, tombstone `409`, `2^40 -> 0.9995 -> 0.99951171875` consecutive settlements, PG `JSONB` `-0.0` & `1e20` retyping roundtrips, O(1) live + `10×` physical quota ceilings, 2 MiB chunked `413`, and `DELETE /auth/account` cleanup across all 4 tables.
- Run `./backend/sql/migrations/0009_apple_auth_and_outbox/rehearse.sh`, `./backend/sql/migrations/0010_sync_settled_stream/rehearse.sh`, and ALL PG integration suites (`pilot_pg_integration.py`, `auth_core_pg_integration.py`, `apple_auth_pg_integration.py`, `sync_settled_pg_integration.py`) locally with 0 skips.
- ONLY AFTER all PG suites pass locally, update `.github/workflows/schema-smoke.yml`:
  - Add `'backend/tests/sync_settled_pg_integration.py'` to `pull_request.paths`.
  - Fresh schema check (`L77-86`): update step label (remove stale `'179 items'`), update expected P6b PASS string to generated `0010` counts, extend table allowlist `10 -> 14`, add `0010/rehearse.sh` step.
  - Keep `'P6b GATE PASS: 90 列 + 61 约束'` ONLY for the two historical `0009` checks, pinning BOTH `P6B_09_FWD` and `P6B_09_NEW` to `git show 649d7efc89defc43f0b10eea3e38976e5955e3d7:docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql`.
  - Wire `sync_settled_pg_integration.py` (with 0-skip JUnit check) into the disposable PG 15.12 job (`pilot_init.sh` `kline_pilot_app` + fresh & migrated DB tests).

---

## Step 6: Full Verification, Quality Gate, L3 Pre-PR Review & PR
Run all checks fresh after final code edits, verify `./scripts/quality-check.sh --incremental --python --shell --swift --base origin/main --enforce-mode lint` (0 blocking findings) and `git diff --name-status origin/main...HEAD` scope boundary check, run L3 Pre-PR Review (`codex_sol_high`) until `VERDICT: PASS`, update `wp-b3-sync-settled-stream-state.md`, push branch, and open PR with WP-B5 disclaimer + non-programmer Chinese acceptance checklist + L3 review record tied to final commit SHA.
