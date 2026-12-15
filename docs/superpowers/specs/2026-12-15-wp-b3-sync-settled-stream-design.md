# WP-B3 Design Spec: Cross-Device Sync A-Path (`0010_sync_settled_stream`)

> **Status**: Draft v8 (remediating all Round-1 through Round-7 L3 Spec Review findings)  
> **Task ID**: `wp-b3-sync-settled-stream` | **Work Class**: `W3 — Full` | **Review Tier**: `L3 — Flagship`  
> **Base (`origin/main`)**: `649d7efc89defc43f0b10eea3e38976e5955e3d7` (`649d7efc`, PR #292, `CONTRACT_VERSION = "1.22"`)  
> **Target Version**: `CONTRACT_VERSION = "1.23"` | OpenAPI `info.version = "1.8"` | PG Migration `0010_sync_settled_stream`

---

## 1. Scope, Boundary & Swift Identity Bridge Ownership

### 1.1 In Scope (Single Focused Subsystem: Backend Sync A-Path)
1. Persistent PostgreSQL storage (`0010_sync_settled_stream`): strictly **4 new tables**, **1 standalone sequence**, and **8 A-path quota/watermark columns** on `public.users`.
2. Wire DTO `payloadVersion: 1` strictly enforcing Swift `ReviewLedger` / `PositionManager` / `PendingSlotCleaner` / `TrainingEngine` / `EpochRepositoryImpl` / `DefaultFileSystemCacheManager` invariants, plus golden fixture `backend/tests/fixtures/sync_settled_v1.json`.
3. Authenticated endpoints `POST /sync/settled/push` and `GET /sync/settled/pull`, forbidding anonymous `legacy_compat` access, protected by a 2 MiB ASGI pre-routing body cap and O(1) quota enforcement under `users FOR UPDATE`.
4. Atomic multi-tenant cascade deletes with tombstone identity protection (`sync_deleted_identities`) and `DELETE /auth/account` cascade cleanup across all 4 A-path tables.
5. Backend snapshot chain sync (`14` app tables, `4` sequences, `CONTRACT_VERSION = "1.23"`, `0009` rehearsal pinned to `649d7efc`, M0.1 Solution B limited strictly to the 7 allowlisted iOS files).

### 1.2 Explicit Non-Goals & Swift Identity Bridge Ownership
- **NO B-Path mutable state**: no `sync_user_settings`, `sync_review_archives`, `sync_pending_states`, `sync_state_seq`, `state_seq_watermark`, or A-B cross-stream watermark logic (`WP-B4`).
- **NO Prod/NAS Ops Changes**: never edit `backend/docker-compose.prod.yml`, `backend/DEPLOY_CLOUD.md`, `docs/runbooks/2026-08-24-qmt-nas-deployment.md`, or prod/NAS tests (`WP-B5`).
- **NO Cash Spend**: local Docker PG 15.12 only.
- **NO Track 1 Conflicts**: never edit iOS UI/rendering/drawing/engine, `.github/scripts/catalyst-*-baseline.txt`, or `project.pbxproj`. On iOS edit strictly only the 7 fixed M0.1 Solution B files.
- **Swift Identity Bridge Ownership**: `WP-B3` delivers the **backend** A-path sync protocol and storage, not an iOS sync client. Local Swift GRDB models use integer PKs (`TrainingEpoch.id`, `TrainingRecord.id`) and omit persisted `epochRevision` on `RecordRepositoryImpl.recordFromRow` reloads. A future iOS sync package owns persisting stable canonical lowercase UUID mappings (`epoch_id`, `record_id`, `op_id`), recording `epochRevision` at settlement time, passing its local active `epoch_id` as `active_epoch_id` during pull (and retiring old active epochs prior to activating replacements), and bootstrapping historical local epochs via Section 4.3's unified replay sequence.

---

## 2. Database Contract (`0010_sync_settled_stream`)

### 2.1 `public.users` Incremental Columns (No B-Path Columns)
Add strictly 8 columns (`BIGINT NOT NULL DEFAULT 0`):
- `sync_payload_bytes`, `sync_live_epochs`, `sync_total_epochs`, `sync_live_records`, `sync_deleted_records`, `sync_live_trade_ops`, `sync_deleted_trade_ops`, `settled_seq_watermark`.

Add 2 validated CHECK constraints on `public.users`:
- `ck_users_sync_settled_nonneg`: all 8 columns `>= 0`.
- `ck_users_sync_epochs_total_ge_live`: `sync_total_epochs >= sync_live_epochs`.

### 2.2 Standalone Sequence
- `CREATE SEQUENCE public.sync_settled_seq AS BIGINT START WITH 1 INCREMENT BY 1 MINVALUE 1 NO MAXVALUE CACHE 1;`
- Explicitly included in `backend/qmt_pilot_db.py` (`_BUSINESS_CATALOG_FINGERPRINT_SQL`) via `OR sc.oid = to_regclass('public.sync_settled_seq')` alongside owned sequences (`klines_id_seq`, `training_sets_id_seq`, `user_identities_id_seq`), and reset in `reset_pilot_db_conn`.

### 2.3 Strictly 4 Business Tables (All `public.`-qualified)
All UUID identity and foreign-key columns are explicitly declared `UUID NOT NULL` so PostgreSQL composite foreign keys never match with partial NULLs.

1. **`public.sync_training_epochs`**:
   - Columns:
     - `user_id TEXT NOT NULL REFERENCES public.users(user_id) ON DELETE CASCADE`
     - `epoch_id UUID NOT NULL`
     - `epoch_number INTEGER NOT NULL CHECK (epoch_number >= 1)`
     - `epoch_version INTEGER NOT NULL DEFAULT 1 CHECK (epoch_version >= 1)`
     - `revision INTEGER NOT NULL DEFAULT 1 CHECK (revision >= 1)`
     - `status VARCHAR(16) NOT NULL CHECK (status IN ('active', 'archived'))`
     - `created_seq BIGINT NOT NULL CHECK (created_seq >= 1)`
     - `archived_seq BIGINT NULL CHECK (archived_seq IS NULL OR archived_seq >= created_seq)`
     - `supersedes_epoch_id UUID NULL`
     - `current_capital DOUBLE PRECISION NOT NULL CHECK (current_capital >= 0 AND current_capital <> 'NaN'::double precision AND current_capital <> 'Infinity'::double precision)` (`>= 0` allows valid `0.0` terminal balance per `TrainingEngine.isSettlementSafe`; `record_create` forbids new settlement if opening `current_capital <= 0`)
     - `last_record_id UUID NULL`
     - `last_op_digest CHAR(64) NOT NULL CHECK (last_op_digest ~ '^[0-9a-f]{64}$')`
     - `sync_seq BIGINT NOT NULL CHECK (sync_seq >= created_seq)`
     - `payload JSONB NOT NULL CHECK (jsonb_typeof(payload) = 'object')`
     - `payload_bytes INTEGER NOT NULL CHECK (payload_bytes > 0)`
     - `created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()`
     - `updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()`
     - `deleted_at TIMESTAMPTZ NULL`
   - Keys, Constraints & Indexes:
     - `PRIMARY KEY (user_id, epoch_id)`
     - `CONSTRAINT ck_sync_epochs_deleted_archived CHECK (deleted_at IS NULL OR status = 'archived')`
     - `CONSTRAINT ck_sync_epochs_status_archived_seq CHECK ((status = 'active' AND archived_seq IS NULL) OR (status = 'archived' AND archived_seq IS NOT NULL))`
     - `uq_sync_training_epochs_single_active`: `UNIQUE (user_id) WHERE status = 'active' AND deleted_at IS NULL`
     - `uq_sync_training_epochs_live_number`: `UNIQUE (user_id, epoch_number) WHERE deleted_at IS NULL`
     - `idx_sync_training_epochs_user_number`: `(user_id, epoch_number DESC)` (reserves deleted `epoch_number`s against reuse)
     - `idx_sync_training_epochs_user_seq`: `(user_id, sync_seq, epoch_id) WHERE deleted_at IS NULL`

2. **`public.sync_training_records`**:
   - Columns: `user_id TEXT NOT NULL REFERENCES public.users(user_id) ON DELETE CASCADE`, `record_id UUID NOT NULL`, `epoch_id UUID NOT NULL`, `epoch_revision INTEGER NOT NULL CHECK (epoch_revision >= 1)`, `sync_seq BIGINT NOT NULL CHECK (sync_seq >= 1)`, `payload JSONB NOT NULL CHECK (jsonb_typeof(payload) = 'object')`, `payload_bytes INTEGER NOT NULL CHECK (payload_bytes > 0)`, `created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()`.
   - Keys & Indexes:
     - `PRIMARY KEY (user_id, record_id)`
     - `CONSTRAINT fk_sync_records_epoch FOREIGN KEY (user_id, epoch_id) REFERENCES public.sync_training_epochs (user_id, epoch_id) ON DELETE CASCADE`
     - `idx_sync_training_records_user_seq`: `(user_id, sync_seq, record_id)`
     - `idx_sync_training_records_epoch_lookup`: `(user_id, epoch_id, epoch_revision)`

3. **`public.sync_trade_operations`**:
   - Columns: `user_id TEXT NOT NULL REFERENCES public.users(user_id) ON DELETE CASCADE`, `op_id UUID NOT NULL`, `record_id UUID NOT NULL`, `op_index INTEGER NOT NULL CHECK (op_index >= 0)`, `sync_seq BIGINT NOT NULL CHECK (sync_seq >= 1)`, `payload JSONB NOT NULL CHECK (jsonb_typeof(payload) = 'object')`, `payload_bytes INTEGER NOT NULL CHECK (payload_bytes > 0)`, `created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()`.
   - Keys & Indexes:
     - `PRIMARY KEY (user_id, op_id)`
     - `CONSTRAINT fk_sync_trade_ops_record FOREIGN KEY (user_id, record_id) REFERENCES public.sync_training_records (user_id, record_id) ON DELETE CASCADE`
     - `CONSTRAINT uq_sync_trade_ops_record_index UNIQUE (user_id, record_id, op_index)`
     - `idx_sync_trade_operations_user_seq`: `(user_id, sync_seq, record_id, op_index)`

4. **`public.sync_deleted_identities`**:
   - Columns: `user_id TEXT NOT NULL REFERENCES public.users(user_id) ON DELETE CASCADE`, `entity_type VARCHAR(24) NOT NULL CHECK (entity_type IN ('epoch', 'record', 'trade_operation'))`, `entity_id UUID NOT NULL`, `cascade_parent_epoch_id UUID NULL`, `deleted_seq BIGINT NOT NULL CHECK (deleted_seq >= 1)`, `deleted_at TIMESTAMPTZ NOT NULL DEFAULT NOW()`.
   - Keys & Indexes:
     - `PRIMARY KEY (user_id, entity_type, entity_id)`
     - `CONSTRAINT ck_sync_deleted_root_shape CHECK ((entity_type = 'epoch' AND cascade_parent_epoch_id IS NULL) OR (entity_type IN ('record', 'trade_operation') AND cascade_parent_epoch_id IS NOT NULL))`
     - `idx_sync_deleted_identities_pull_seq`: `(user_id, deleted_seq, entity_type, entity_id) WHERE cascade_parent_epoch_id IS NULL`

### 2.4 Exact Post-`0009` Baseline Preflight, Lock Order & Rollback Guard
- **`0010/forward.sql`**: single `BEGIN ... COMMIT` transaction with `SET LOCAL search_path = pg_catalog, public;`.
  1. Fails closed if any of the 4 `public.sync_*` tables, `public.sync_settled_seq`, or 8 `public.users` sync columns already exist (no `IF NOT EXISTS`).
  2. Verifies `0009` prerequisite tables exist (`users`, `refresh_tokens`, `user_identities`, `apple_auth_challenges`, `apple_revocation_outbox`, `user_training_sets`).
  3. Acquires `LOCK TABLE public.users IN ACCESS EXCLUSIVE MODE;`.
  4. Validates exact post-`0009` (`649d7efc`) `public.users` catalog signature via `EXCEPT` symmetric difference against the pinned `649d7efc` definitions:
     - **7 columns** (`attname`, `pg_catalog.format_type(atttypid, atttypmod)`, `attnotnull`, `pg_catalog.pg_get_expr(adbin, adrelid)`): `user_id text NOT NULL ''`, `email text NULL ''`, `password_hash text NULL ''`, `display_name text NULL ''`, `status character varying(16) NOT NULL 'active'::character varying`, `created_at timestamp with time zone NOT NULL now()`, `updated_at timestamp with time zone NOT NULL now()`.
     - **7 constraints** (`conname`, `pg_catalog.pg_get_constraintdef(oid)`, `convalidated = true`): exact PG definitions for `ck_users_display_name_len`, `ck_users_email_normalized`, `ck_users_email_password_pair`, `ck_users_password_hash_nonempty`, `ck_users_status`, `ck_users_user_id`, `users_pkey`.
     - **2 indexes** (`relname`, `pg_catalog.pg_get_indexdef(indexrelid)`, `indisvalid AND indisready = true`): `CREATE UNIQUE INDEX users_pkey ON public.users USING btree (user_id)` and `CREATE UNIQUE INDEX uq_users_email_lower ON public.users USING btree (lower(email)) WHERE (email IS NOT NULL)`.
  5. Applies DDL and grants `SELECT, INSERT, UPDATE, DELETE` on the 4 `public.sync_*` tables plus `USAGE, SELECT` on `SEQUENCE public.sync_settled_seq` to existing non-superuser/non-owner roles holding full DML on `public.users` and `public.refresh_tokens`.
- **`0010/rollback.sql`**: single `BEGIN ... COMMIT` transaction. Locks `users -> sync_training_epochs -> sync_training_records -> sync_trade_operations -> sync_deleted_identities` in `ACCESS EXCLUSIVE MODE`. Fails closed (`RAISE EXCEPTION`) if any of the 4 tables has rows or any `public.users` row has non-zero A-path counters/watermark unless `current_setting('kline.rollback_confirm', true) = 'ALLOW_DROP_POPULATED_SYNC_SETTLED'`. Drops tables leaf-to-root without `IF EXISTS`, drops `SEQUENCE public.sync_settled_seq`, drops the 2 CHECKs and 8 columns on `public.users`.
- **Rollback Sequence Recovery**: Destructive `0010/rollback.sql` clears server A-path state and restarts `sync_settled_seq` at `1`; re-forward after destructive rollback requires wiping/rebootstrapping client sync cursors (`since_seq = 0`, documented in `0010/README.md`).

---

## 3. Wire DTO `payloadVersion: 1` & Ledger Invariants

All wire payloads and push operations require `payloadVersion: 1` (strict Python `int`, rejecting `bool`) and `extra="forbid"`. Integer bounds enforce `INT32` (`<= 2_147_483_647`) and `INT64` (`<= 9_223_372_036_854_775_807`); incrementing `epoch_version` or `revision` fails closed (`409`/`422`) before exceeding `INT32_MAX`. Golden fixture: `backend/tests/fixtures/sync_settled_v1.json`.

### 3.1 Canonical Identifiers & Serialization
- **Canonical Lowercase UUID Rule**: Every UUID (`epoch_id`, `retire_epoch_id`, `new_epoch_id`, `record_id`, `op_id`, `active_epoch_id`, `payload.epochId`) MUST match `^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$`. Any uppercase hex or malformed string yields `422 validation_error`. PG SQL casts `$x::uuid`.
- **Canonical Serialization Bytes, JSONB Readback Retyping & Signed-Zero Normalization**: Before canonical JSON byte counting (`payload_bytes`), `op_digest` computation, PostgreSQL `JSONB` storage, pull serialization, or retry comparison, run explicit field-by-field schema retyping on both ingress inputs and PostgreSQL `JSONB` readbacks — re-coercing every declared `int` vs finite `float` field (including exponent-form floats such as `1e20` that PG `JSONB` may render as integer tokens) and converting IEEE `-0.0` to `0.0` (`0.0 if val == 0.0 else val`) so PG `JSONB` roundtrips preserve exact `payload_bytes` and `op_digest`. Compute `payload_bytes = len(json.dumps(canonical_payload_dict, sort_keys=True, separators=(",", ":"), ensure_ascii=False).encode("utf-8"))`.
- **Finite Numerics**: Reject `NaN`, `+Inf`, `-Inf`, and `bool` for all numeric fields.

### 3.2 Entity Payloads (`payloadVersion: 1`)
1. **Epoch Payload** (`TrainingEpoch.swift` & `EpochRepositoryImpl.swift`):
   - `epochNumber`: `int` (`1 <= x <= INT32_MAX`),
   - **Deterministic Metadata Pipeline** (`customName`, `note`, applied identically across `epoch_create`, `epoch_update`, and `epoch_reset_empty`): (1) trim leading/trailing Unicode whitespace & newlines (whitespace-only -> `null`), (2) normalize interior `\r\n` and `\r` to `\n`, (3) reject other C0/DEL control chars (`[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]` -> `422 validation_error`), (4) enforce Unicode extended grapheme cluster count (`customName <= 30`, `note <= 120`, matching Swift `String.count`) plus a generous UTF-8 byte ceiling (`customName <= 512` bytes, `note <= 2048` bytes). The future Swift bridge handles any local value violating control-char or byte ceilings non-destructively (explicit sync validation error without silent truncation).
   - `initialCapital`: `float` finite `> 0.0`, `startedAt`: `int` (`0 <= x <= INT64_MAX`), `endedAt`: `int | null` (`null` iff `status == "active"`; required & `>= startedAt` when `status == "archived"`), `status`: `"active" | "archived"`, `revision`: `int` (`1 <= x <= INT32_MAX`).
2. **Record Payload** (`AppState.swift` `TrainingRecord`, `PendingSlotCleaner.swift`, `DefaultFileSystemCacheManager.swift`):
   - `trainingSetFilename`: `str` (`1..255` chars, no control chars `[\x00-\x1f\x7f]`, no `/`, `\`, `..`, no leading `.staging-`, must end case-insensitively in `.zip` or `.sqlite` per `DefaultFileSystemCacheManager.swift:151-175`; wire preserves the persisted `.zip` or `.sqlite` filename verbatim as stored by Swift `TrainingRecord`).
   - `trainingSetSchemaVersion`: `int` (`1 <= x <= 100`), `createdAt`: `int` (`0 <= x <= INT64_MAX`), `stockCode`: `str` (`1..16`, no control chars), `stockName`: `str` (`1..64`, no control chars), `startYear`: `int` (`1900..2200`), `startMonth`: `int` (`1..12`), `totalCapital`: `float` finite `> 0.0`, `profit`: `float` finite, `returnRate`: `float` finite, `maxDrawdown`: `float` finite **`-1.0 - 1e-6 <= maxDrawdown <= 0.0`**, `buyCount`: `int` (`0..INT32_MAX`), `sellCount`: `int` (`0..INT32_MAX`), `feeSnapshot`: `{ "commissionRate": float (finite >= 0.0), "minCommissionEnabled": bool }`, `finalTick`: `int` (`0..INT32_MAX`), `epochId`: canonical lowercase UUID (`== op.epoch_id`), `epochRevision`: `int` (`== op.epoch_revision`).
3. **Trade Operation Item** (inside `record_create.trade_operations` ONLY):
   - `op_id`: canonical lowercase UUID, `op_index`: `int` (`0..N-1` contiguous, `<= INT32_MAX`), `payloadVersion`: `1`, `payload`: `{ globalTick (0..finalTick), period ("monthly"|"weekly"|"daily"|"60m"|"30m"|"15m"|"5m"|"3m"|"1m"), direction ("buy"|"sell"), price (finite > 0.0), shares (1..INT32_MAX; % 100 == 0 for buy, and % 100 == 0 or == holding on sell), positionTier ("1/5"|"2/5"|"3/5"|"4/5"|"5/5"), commission (finite >= 0.0), stampDuty (== 0.0 for buy; finite >= 0.0 for sell), totalCost (finite > 0.0 for buy; signed finite for sell matching quote.proceeds), createdAt (0..INT64_MAX) }`.

### 3.3 Atomic Record + Trade Operations, Quote Arithmetic & Binary64-Exact Fold
There is NO standalone `trade_operation_create` push op. Every `record_create` validates BEFORE mutating (`422 validation_error` on ledger/quote violation):
1. `len(trade_operations) <= settings.sync_max_ops_per_record` (default `2_000`), contiguous `op_index = 0..N-1`, distinct `op_id`s, `buyCount` & `sellCount` match exact operation counts.
2. Within the locked `users FOR UPDATE` transaction, initialize the fold from **`canonical_opening = epoch.current_capital`** (matching `EpochRepositoryImpl.finalizeSession:231-249`):
   - Require `epoch.current_capital > 0` (`409 zero_opening_capital`) and `abs(record.totalCapital - canonical_opening) <= 1e-6` (`409 capital_chain_conflict`).
   - Quote arithmetic helper (`quote_tol(expected) = max(1e-6, 1e-12 * abs(expected))`, derived from `TradeCalculator.swift`; because `quote_tol(5.0) == 1e-6`, even high-notional trades cannot erase `minCommissionAmount = 5.0`): `notional = op.price * op.shares` finite `> 0.0`; `expected_commission = max(5.0, notional * feeSnapshot.commissionRate)` if `feeSnapshot.minCommissionEnabled` else `notional * feeSnapshot.commissionRate` (`math.isfinite(expected_commission)`).
   - Fold ops sorted by `(globalTick, op_index)` starting at `cash = canonical_opening`, `shares = 0`, `average_cost = 0.0`, `total_invested = 0.0`:
     - `buy`: `op.shares % 100 == 0`, `op.stampDuty == 0.0`, `abs(op.commission - expected_commission) <= quote_tol(expected_commission)`, and if `feeSnapshot.minCommissionEnabled`: `op.commission >= 5.0 - 1e-9`; `expected_total_cost = notional + expected_commission` (`math.isfinite(expected_total_cost) and expected_total_cost > 0.0`), `abs(op.totalCost - expected_total_cost) <= max(1e-6, 1e-12 * max(abs(notional), abs(expected_commission), abs(expected_total_cost)))`. Advance fold using canonical **`expected_total_cost`**: `op.shares <= INT64_MAX - shares`, `math.isfinite(total_invested + expected_total_cost)`, `new_cash = cash - expected_total_cost >= -1e-6` finite; update `shares`, `total_invested`, `average_cost = total_invested / shares`, `cash = new_cash`; verify `PositionManager.invariantsHold`.
     - `sell`: `op.shares <= shares`, `op.shares == shares or op.shares % 100 == 0`, `expected_stamp = notional * 0.0005` (`math.isfinite(expected_stamp)`), `abs(op.commission - expected_commission) <= quote_tol(expected_commission)`, and if `feeSnapshot.minCommissionEnabled`: `op.commission >= 5.0 - 1e-9`; `abs(op.stampDuty - expected_stamp) <= quote_tol(expected_stamp)`, `expected_proceeds = notional - expected_commission - expected_stamp` finite (signed allowed), `abs(op.totalCost - expected_proceeds) <= max(1e-6, 1e-12 * max(abs(notional), abs(expected_commission), abs(expected_stamp), abs(expected_proceeds)))`. Advance fold using canonical **`expected_proceeds`**: **`new_cash = cash + expected_proceeds` MUST be finite and `>= 0.0` immediately after EVERY individual sell** (`TradeCalculator.swift:124-125`); update `remaining = shares - op.shares`, if `0`: zero out `shares = 0, average_cost = 0.0, total_invested = 0.0`, else `total_invested = average_cost * remaining`, `cash = new_cash`.
   - **Terminal Settlement Checks**: `shares == 0`, `math.isfinite(cash) and cash >= 0.0`. Compute `expected_profit = cash - canonical_opening` and `expected_return_rate = expected_profit / canonical_opening`; require `math.isfinite(expected_profit) and math.isfinite(expected_return_rate)`, `abs(record.profit - expected_profit) <= max(1e-6, 1e-12 * max(abs(canonical_opening), abs(cash)))`, `abs(record.returnRate - expected_return_rate) <= 1e-6 * max(1.0, abs(expected_return_rate))`, and `math.isfinite(canonical_opening + record.profit)`.
   - **Authoritative Binary64 Capital Transition**: update `epoch.current_capital = max(0.0, float(canonical_opening) + float(record.profit))` — bit-for-bit identical to Swift `EpochRepositoryImpl.swift:249` (`max(0, canonicalOpening + record.profit)`), eliminating binary64 ULP divergence after large losses (e.g., `2^40 -> 0.9995 -> 0.99951171875` across consecutive settlements).

---

## 4. Push Operations, Chronological Replay & Normative Quotas

### 4.1 Push Envelope & Normative Quota Formulas (`POST /sync/settled/push`)
- Request: `{ "ops": [ ... ] }` (`1 <= len(ops) <= settings.sync_max_ops_per_push`, default `200`).
- Response (`200 OK`): `{ "results": [ { "op_index": int, "kind": str, "status": "applied" | "idempotent", "sync_seq": int, "epoch_version"?: int, "revision"?: int } ], "settled_seq_watermark": int }`.
- Every push tx runs **`SELECT ... FROM public.users WHERE user_id = $1 FOR UPDATE`** and checks `status = 'active'` BEFORE calling `nextval('public.sync_settled_seq')` or touching any `sync_*` table.
- **Normative Byte & Quota Rules**:
  - `users.sync_payload_bytes` equals exact sum of canonical UTF-8 `payload_bytes` of **live** epochs (`deleted_at IS NULL`), **live** records, and **live** trade operations.
  - Quota checks inspect **projected** O(1) counters on the locked `users` row after each op against:
    - Live ceilings: `sync_payload_bytes <= sync_max_payload_bytes`, `sync_live_epochs <= sync_max_live_epochs`, `sync_live_records <= sync_max_live_records`, `sync_live_trade_ops <= sync_max_live_trade_ops`.
    - `10×` physical ceilings: `sync_total_epochs <= 10 * sync_max_live_epochs`, `sync_live_records + sync_deleted_records <= 10 * sync_max_live_records`, `sync_live_trade_ops + sync_deleted_trade_ops <= 10 * sync_max_live_trade_ops`.
    - Exceeding any bound aborts with `409 sync_quota_exceeded`. Quota checks are strictly O(1); only `epoch_delete` runs indexed child enumeration to gather rows & tombstones.
  - Every mutating op (including `epoch_delete`) advances `users.settled_seq_watermark = GREATEST(settled_seq_watermark, seq)` in the same transaction.

### 4.2 Discriminated Push Operations (`payloadVersion: 1`, Exact Schemas & Retries)
1. **`epoch_create`**: `{ kind: "epoch_create", payloadVersion: 1, epoch_id: UUID, payload: EpochPayload }`:
   - `op_digest = sha256(canonical("epoch_create", epoch_id, payload))` (explicitly stored in `last_op_digest` on INSERT).
   - Tombstone check (`409 identity_tombstoned`).
   - **Single Idempotency Predicate**: `(user_id, epoch_id)` exists (`deleted_at IS NULL`) AND `epoch_version == 1` AND `last_op_digest == op_digest` -> returns `idempotent` (`sync_seq = created_seq, epoch_version = 1, revision = existing.revision`); any other collision -> `409 epoch_id_conflict`.
   - Requires `payload.status == 'active'` (`409 epoch_transition_forbidden` otherwise), `sync_live_epochs == 0` (subsequent epochs MUST use `epoch_rollover`), and `payload.epochNumber > COALESCE(MAX(epoch_number), 0)` across all live+deleted `sync_training_epochs` (`409 epoch_number_conflict`). Sets `created_seq = sync_seq = seq`, `archived_seq = NULL`, `current_capital = payload.initialCapital`, `last_op_digest = op_digest`.
2. **`epoch_update`**: `{ kind: "epoch_update", payloadVersion: 1, epoch_id: UUID, base_epoch_version: int >= 1, custom_name: str | null, note: str | null }` (**explicit required nullable fields; omitting either key returns `422 validation_error`**):
   - Metadata-only (`customName`, `note`) on a live epoch. Compute `op_digest = sha256(canonical("epoch_update", base_epoch_version, norm_custom_name, norm_note))`.
   - **Single Idempotency Predicate**: `deleted_at IS NULL AND epoch_version == base_epoch_version + 1 AND last_op_digest == op_digest`.
   - Otherwise requires `deleted_at IS NULL AND epoch_version == base_epoch_version` (`409 epoch_version_conflict`) and `epoch_version < INT32_MAX`. Atomically sets **`epoch_version = base_epoch_version + 1`**, rebuilds JSON `payload` & `payload_bytes`, preserves `created_seq` & `archived_seq`, updates `sync_seq = seq`, `last_op_digest = op_digest`, `sync_payload_bytes`, and `settled_seq_watermark`.
3. **`epoch_rollover`**: `{ kind: "epoch_rollover", payloadVersion: 1, retire_epoch_id: UUID, base_epoch_version: int >= 1, ended_at: int, new_epoch_id: UUID, new_payload: EpochPayload }`:
   - Requires `new_payload.status == 'active'`, `new_payload.endedAt is None`, `new_payload.revision == 1`, `new_epoch_id != retire_epoch_id`, neither tombstoned.
   - `op_digest = sha256(canonical("epoch_rollover", retire_epoch_id, base_epoch_version, ended_at, new_epoch_id, new_payload))`.
   - **Single Idempotency Predicate**: `retire_epoch` is live `'archived'` with `epoch_version == base_epoch_version + 1 AND last_op_digest == op_digest`, AND `new_epoch` exists live with `supersedes_epoch_id == retire_epoch_id` -> returns `idempotent` (`sync_seq = retire_epoch.archived_seq`).
   - Fresh transition: `retire_epoch` live `'active'`, `epoch_version == base_epoch_version`, `epoch_version < INT32_MAX`, `ended_at >= retire_epoch.payload.startedAt`, `new_payload.startedAt >= ended_at`, `MAX(all epoch_number) < INT32_MAX`, `new_payload.epochNumber > MAX(all epoch_number)`. Allocates 1 `seq`: archives `retire_epoch` (SQL `status = 'archived'` **AND JSON `payload.status = 'archived'` + `payload.endedAt = ended_at`**, updated `payload_bytes`, **`epoch_version = base_epoch_version + 1`**, `archived_seq = seq`, `sync_seq = seq`, `last_op_digest = op_digest`) and inserts `new_epoch` (`created_seq = seq`, `sync_seq = seq`, `supersedes_epoch_id = retire_epoch_id`, `current_capital = new_payload.initialCapital`, `last_op_digest = sha256(canonical("epoch_create", new_epoch_id, new_payload))`).
4. **`epoch_reset_empty`**: `{ kind: "epoch_reset_empty", payloadVersion: 1, epoch_id: UUID, base_epoch_version: int >= 1, started_at: int, initial_capital: float > 0, custom_name: str | null, note: str | null }`:
   - Compute `op_digest = sha256(canonical("epoch_reset_empty", base_epoch_version, started_at, initial_capital, norm_custom_name, norm_note))`.
   - **Single Idempotency Predicate**: `deleted_at IS NULL AND epoch_version == base_epoch_version + 1 AND last_op_digest == op_digest`.
   - Otherwise requires live `'active'` epoch with `epoch_version == base_epoch_version`, `epoch_version < INT32_MAX`, `revision < INT32_MAX`, indexed `NOT EXISTS (SELECT 1 FROM public.sync_training_records WHERE user_id = $1 AND epoch_id = $2)`. Atomically updates JSON `payload` (`startedAt`, `initialCapital`, `customName`, `note`, `revision = old + 1`), `payload_bytes`, `revision`, `epoch_version`, `current_capital = initial_capital`, `last_op_digest`, `sync_seq = seq`, `sync_payload_bytes`, `settled_seq_watermark`.
5. **`epoch_delete`**: `{ kind: "epoch_delete", payloadVersion: 1, epoch_id: UUID, base_epoch_version: int >= 1 }`:
   - Idempotent ONLY if `('epoch', epoch_id)` already exists in `sync_deleted_identities`.
   - Requires live `'archived'` epoch (`409 cannot_delete_active_epoch`) with `epoch_version == base_epoch_version`.
   - Under `users FOR UPDATE`, all SQL predicates/JOINs carry `WHERE user_id = $1`: enumerates child records & ops, allocates 1 `seq`, inserts tombstones (`('epoch', epoch_id, NULL)` + cascaded children with `cascade_parent_epoch_id = epoch_id`), deletes `sync_trade_operations` & `sync_training_records`, soft-deletes `sync_training_epochs` (`deleted_at = NOW(), sync_seq = seq`), updates live/deleted/byte counters & `settled_seq_watermark`.
6. **`record_create`**: `{ kind: "record_create", payloadVersion: 1, record_id: UUID, epoch_id: UUID, epoch_revision: int >= 1, record: RecordPayload, trade_operations: list[TradeOpItem] }`:
   - Tombstone check (`'epoch'`, `'record'`, all `'trade_operation'`) -> `409 identity_tombstoned`.
   - **Idempotency check FIRST**: matching `(user_id, record_id)` canonical record + ordered ops -> `idempotent`; else `409 record_id_conflict`.
   - Parent check: live `'active'` epoch (`409 epoch_archived` if archived), `epoch.revision == epoch_revision` (`409 stale_epoch_revision`), Section 3.3 authoritative fold (`canonical_opening = epoch.current_capital`), updates parent `sync_training_epochs` with `current_capital = max(0.0, float(canonical_opening) + float(record.profit))`, `last_record_id = record_id`, **`sync_seq = seq`** (sharing the single allocated `seq` so every epoch projection mutation strictly advances `sync_seq`, while `epoch_version`, `created_seq`, `archived_seq`, and `last_op_digest` remain untouched for CAS & create/update retries), and `updated_at = NOW()`; inserts record + `0..N` trade ops with the same `sync_seq = seq`, updates `users` counters & watermark.

### 4.3 Unified Chronological Bootstrap Replay Contract
There is ONE legal sequence to bootstrap historical local epochs & records (across 1 or multiple push calls):
1. Sort intact epochs by `epochNumber ASC`; bootstrap the oldest intact epoch `e1` via `epoch_create(status='active', epochNumber=e1.epochNumber, revision=e1.revision)`.
2. Replay each epoch's settled records strictly in **`localRecordId ASC`** order (`training_records.id ASC`, the authoritative settlement commit sequence enforced by `EpochRepositoryImpl.finalizeSession`, NOT wall-clock `createdAt ASC`, which can move backwards across settlements).
3. Transition to the next epoch `e_{k+1}` via `epoch_rollover(..., new_payload={revision: 1, ...})`.
4. **If `e_{k+1}` had been reset while empty (`e_{k+1}.revision > 1`) prior to settling its records**: immediately emit `(e_{k+1}.revision - 1)` `epoch_reset_empty` ops (advancing `revision` from `1` to `e_{k+1}.revision` while empty and setting `e_{k+1}`'s post-reset `startedAt`/`initialCapital`/`customName`/`note`), THEN replay `e_{k+1}`'s records in step 2.
5. **Deterministic Full Preflight & Legacy Broken-Chain Classification (`AppDBMigrations+0011`)**: `WP-B3` server strictly enforces full Section 3.2 DTO and Section 3.3 ledger/quote integrity (`422 validation_error` / `409 capital_chain_conflict`). Because `seed0011WithRecords` does not store a split-reason flag and can also leave a corrupted `returnRate` or broken `trade_operations` on an `active` or `archived` epoch (`AppDBMigrations+0011.swift:162-190, 221-244`), the future Swift identity bridge runs the **full Section 3.2 + Section 3.3 preflight** (payload invariants, `TradeCalculator` quote arithmetic + per-sell `new_cash >= 0`, `ReviewLedger` fold, `returnRate`, `profit`, and carried canonical `canonical = max(0.0, float(canonical) + float(rec.profit))` starting from `epoch.initialCapital`) over **EVERY local epoch (`archived` AND `active`) BEFORE sending the first `POST /sync/settled/push` request**:
   - Archived historical epochs failing this full `replay_intact` check remain local-only (excluded from push); the bridge selects only the earliest contiguous `replay_intact` suffix extending through the current `active` epoch.
   - **If the current `active` epoch itself fails full Section 3.2 + Section 3.3 preflight**: stop **non-destructively BEFORE issuing the first push** (`unreplayable_active_local_epoch`), leaving SQLite untouched and writing nothing to the server so no partial prefix is pushed.

---

## 5. Bounded Topological Paginated Pull & Multi-Page Reconciliation (`GET /sync/settled/pull`)

- Query parameters: `since_seq: int >= 0` (default `0`), `limit: int` (`1 <= limit <= settings.sync_max_pull_limit`, default `100`, max `500`), optional `active_epoch_id: canonical lowercase UUID` (`422` if malformed/uppercase).
  - **Mapped vs Unmapped Local Active Seed (`AppDBMigrations+0011.swift:120-160, 274-282`)**: `active_epoch_id` is **REQUIRED** whenever the client holds a server-mapped local active epoch. Clients holding only an unmapped local active epoch omit `active_epoch_id`.
- **Exact Pulled Item Schemas (`200 OK`)**:
  - Top-level: `{ "epochs": EpochItem[], "closure_epochs": EpochItem[], "records": RecordItem[], "trade_operations": TradeOpItem[], "deleted_identities": DeletedIdentityItem[], "closure_deleted_identities": DeletedIdentityItem[], "next_seq": int, "settled_seq_watermark": int, "has_more": bool }`.
  - `EpochItem`: `{ epoch_id, epoch_number, revision, epoch_version, status, current_capital, last_record_id, supersedes_epoch_id, created_seq, archived_seq, sync_seq, payloadVersion: 1, payload: EpochPayload }`.
  - `RecordItem`: `{ record_id, epoch_id, epoch_revision, sync_seq, payloadVersion: 1, payload: RecordPayload }`.
  - `TradeOpItem`: `{ op_id, record_id, epoch_id, op_index, sync_seq, payloadVersion: 1, payload: TradeOpPayload }`.
  - `DeletedIdentityItem`: `{ entity_type, entity_id, cascade_parent_epoch_id, sync_seq }`.
- **Strict Response & Work Bounds (Zero Range Scans)**:
  - **Cursor item bound**: `len(epochs) + len(records) + len(deleted_identities) <= limit` (except 1st-group single-`sync_seq` mutations spanning 2 cursor items at `limit = 1`: `epoch_rollover` with 2 epochs OR `record_create` with updated parent epoch + inserted record, or a 1st-group `record` exceeding `sync_max_pull_trade_ops`). Subsequent `seq` groups stop immediately before exceeding `limit` cursor items OR `settings.sync_max_pull_trade_ops` (default `5_000`) cumulative trade operations.
  - **Closure item bound (separate from cursor `limit`)**: total items across `closure_epochs` + `closure_deleted_identities` is at most **`len(records) + 2`** (`<= len(records)` missing live parent epochs, plus at most `1` retired client `active_epoch_id` item, plus at most `1` superseded predecessor item of the single server active epoch; hard ceiling `<= limit + 2 <= 502`).
  - **Closure DB read bound**: strictly O(1) indexed PK lookups — at most **`len(distinct_parent_epochs) + 4`** point lookups (`<= len(distinct_parent_epochs)` parent `sync_training_epochs` PK reads, `<= 2` PK reads for `active_epoch_id` row + tombstone, `<= 2` PK reads for active `supersedes_epoch_id` row + tombstone; hard ceiling `<= limit + 4 <= 504` point PK reads, **0 range scans**).
- **Execution inside `REPEATABLE READ READ ONLY` transaction**:
  1. **FIRST statement**: `SELECT status, settled_seq_watermark FROM public.users WHERE user_id = $1` (missing/inactive -> `401`). Every query and join predicate carries explicit `WHERE user_id = $1`.
  2. Select bounded candidate `(seq, entity_kind, entity_id)` keys with `seq > since_seq` from indexed `sync_training_epochs` (`WHERE deleted_at IS NULL`), `sync_training_records`, and `sync_deleted_identities` (`WHERE cascade_parent_epoch_id IS NULL`) before hydrating & retyping JSONB payloads (Section 3.1); compute `page_max_seq` strictly from cursor-selected groups.
  3. **Parent & Client Active Retirement Closure (Strictly Excluded from `next_seq`)**:
     - Parent closure: for each distinct `r.epoch_id` in `records[]` that is **NOT already present in `epochs[]`** (e.g., when a subsequent mutation advanced `epoch.sync_seq > page_max_seq`), look up `(user_id, r.epoch_id)` by PK and attach to `closure_epochs`.
     - Active retirement closure: inspect ALL `'active'` epochs across `epochs[]` + `closure_epochs[]`:
       - If `active_epoch_id` was supplied and differs from that active epoch: look up `(user_id, active_epoch_id)` by PK in `sync_training_epochs` (+ `sync_deleted_identities` if deleted) and attach archived row to `closure_epochs` or `'epoch'` tombstone to `closure_deleted_identities`.
       - If incoming active epoch's `supersedes_epoch_id` is not yet in `epochs`/`closure_epochs`/`deleted_identities`, attach its archived row or `'epoch'` tombstone via O(1) PK lookup.
  4. **Strict Non-Rewinding Cursor**: `next_seq = page_max_seq` if any cursor group returned, else `since_seq` (`since_seq > settled_seq_watermark` returns empty arrays, `has_more = false`, `next_seq = since_seq`).
- **Cross-Snapshot Multi-Page Reconciliation & Atomic GRDB Apply (Client Sync Contract)**:
  1. Because each HTTP page executes in its own `REPEATABLE READ` snapshot, multi-page pulls buffer all pages in memory until `has_more == false` BEFORE opening a single local SQLite write tx, then reconcile across snapshots via four deterministic rules:
     - **Typed `(entity_type, entity_id)` Tombstone Dominance**: tombstones match strictly by `(entity_type, entity_id)` tuple (never bare UUID, since entity types have disjoint ID spaces): `('epoch', E)` suppresses `('epoch', E)` plus all `('record', *)` / `('trade_operation', *)` referencing `epoch_id == E`; `('record', R)` suppresses `('record', R)` plus all `('trade_operation', *)` referencing `record_id == R`; `('trade_operation', O)` suppresses `('trade_operation', O)`.
     - **Highest `(sync_seq, epoch_version)` Wins + Same-Key Consistency Guard**: for repeated `(entity_type, entity_id)` across pages (including `closure_epochs`), keep strictly the entry with highest `(sync_seq, epoch_version)`. Because `record_create` and all epoch mutations advance `epoch.sync_seq`, no two distinct epoch projections can legitimately share `(sync_seq, epoch_version)`; if any duplicate `(entity_type, entity_id, sync_seq, epoch_version)` has mismatched projection fields (`current_capital`, `last_record_id`, `payload`, `status`, etc.), abort the in-memory batch WITHOUT advancing SQLite `settled_sync_cursor` and restart a fresh buffered pull from prior persisted `since_seq`.
     - **Active Uniqueness & Parent/Child Guard**: at most one non-tombstoned `'active'` epoch survives (`highest (sync_seq, created_seq)` wins, suppressing any predecessor matching its `supersedes_epoch_id`); if cross-snapshot skew still leaves conflicting active epochs or orphan children, abort without advancing cursor and restart from prior `since_seq`.
  2. **Pristine Unmapped Local Active Seed vs Server History (`AppDBMigrations+0011` & `SettingsDAOImpl`)**:
     - An unmapped local active epoch is replaceable ONLY when it matches the **exact pristine-seed predicate**: `training_epoch_sequence.allows_missing_total_capital == 1 AND next_number == 2`, single local `training_epochs` row (`epoch_number == 1`, `revision == 1`, `status == 'active'`, `custom_name IS NULL`, `note IS NULL`, `initial_capital == AppSettings.defaultTotalCapital`), **no persisted capital settings (`NOT EXISTS (SELECT 1 FROM settings WHERE key IN ('total_capital', 'initial_capital'))`)**, `0` `training_records`, `0` `pending_training`, and `0` `pending_replay`. Any configured capital (`SettingsDAOImpl.saveSettings` writing `initial_capital`, or `setTotalCapital` writing `total_capital`) or pending session makes the seed **non-pristine**.
     - Server non-emptiness is detected via **`settled_seq_watermark > 0`** (even if cursor arrays are empty, e.g., compacted/closed batches).
     - The atomic replacement/abort check MUST **re-verify this exact pristine-seed predicate inside the same `BEGIN IMMEDIATE ... COMMIT` SQLite write transaction** immediately before mutating any local row:
       - If local state is **pristine unmapped** (inside `BEGIN IMMEDIATE`) and `settled_seq_watermark > 0` (reconciled batch provides server epoch(s)): delete the pristine local seed in that transaction before inserting synced epochs.
       - If local state is **non-pristine unmapped** (inside `BEGIN IMMEDIATE`) and `settled_seq_watermark > 0`: abort fail-closed (`unmapped_nonpristine_local_epoch`) and roll back, preserving local history/settings/pending state without silent overwrite.
  3. **Single Atomic SQLite Commit (`BEGIN IMMEDIATE ... COMMIT`)**: apply **tombstones -> archived epochs -> surviving active epoch -> records -> trade operations**, set `settings.total_capital = surviving_active_epoch.current_capital` (when a surviving active epoch exists), and advance persisted `settled_sync_cursor = final_page.next_seq` atomically in one transaction.

---

## 6. Auth, 2 MiB ASGI Body Limit & Error Stage Precedence

- Both `/sync/settled/push` and `/sync/settled/pull` require `auth_routes._require_managed_user`; anonymous `legacy_compat` requests strictly fail `401 {"error": "unauthorized"}`.
- `SyncBodyLimitMiddleware` (pure ASGI in `backend/app/main.py`, inside `rate_limit_middleware` alongside `AuthBodyLimitMiddleware`): `MAX_SYNC_BODY_BYTES = 2_097_152` on `/sync` and `/sync/*`.
- Exact error precedence by processing stage:
  1. Outer `rate_limit_middleware`: `429 {"error": "rate_limited"}`.
  2. `SyncBodyLimitMiddleware`: invalid/mismatched `Content-Length` or disconnect -> `422 {"error": "validation_error"}`; `Content-Length > 2 MiB` or streamed chunked overflow `> 2 MiB` -> `413 {"error": "payload_too_large"}`.
  3. Routing: `404 {"error": "not_found"}` / `405 {"error": "method_not_allowed"}`.
  4. `_require_managed_user`: `401 {"error": "unauthorized"}` / per-user `429 {"error": "rate_limited"}` / DB-down `503 {"error": "service_unavailable"}`.
  5. Manual request JSON/query validation inside handler (runs AFTER Stage 4!): `422 {"error": "validation_error"}`.
  6. Repository transaction: `409` (`{"error": "sync_quota_exceeded"}` or specific conflict code) / `401 {"error": "unauthorized"}` / `503 {"error": "service_unavailable"}`.
- All `/sync/*` and `/auth/*` responses (including outer `429`, `404`, `405`, `500`, `503`) include `Cache-Control: no-store, Pragma: no-cache`, and all error responses on `/sync/*` and `/auth/*` return JSON `{"error": ...}` (success responses like `DELETE /auth/account` `204` retain existing contracts).

---

## 7. Startup Gate, Account Deletion & Snapshot Chain Sync

- **Lifespan Gate (`backend/app/main.py`)**: Startup `schema_ready` check verifies ALL 4 `public.sync_*` tables AND `public.sync_settled_seq` exist when `DATABASE_URL` is configured.
- **Account Deletion Cascade (`DELETE /auth/account`)**: `AsyncpgAuthRepository` locks `public.users FOR UPDATE`, deletes leaf-to-root with `WHERE user_id = $1` across `sync_deleted_identities`, `sync_trade_operations`, `sync_training_records`, `sync_training_epochs` before `DELETE FROM public.users WHERE user_id = $1`. `InMemoryAuthRepository` clears attached sync repo for `user_id`.
- **Snapshot Chain, Fresh Pilot Grants & `0009` Pinning**:
  - `backend/sql/pilot_init.sh`: grant `SELECT, INSERT, UPDATE, DELETE` on `public.sync_training_epochs`, `public.sync_training_records`, `public.sync_trade_operations`, `public.sync_deleted_identities` and `USAGE, SELECT` on `SEQUENCE public.sync_settled_seq` to `kline_pilot_app`.
  - `backend/qmt_pilot_db.py`: set `CONTRACT_VERSION = "1.23"`; add all 4 `sync_*` tables to `PILOT_REQUIRED_TABLES` (`16` total = `14` app + `2` pilot) and `PILOT_RESET_TABLES` (explicitly listing all 4 tables since `TRUNCATE ONLY` skips FK children); add `ALTER SEQUENCE public.sync_settled_seq RESTART WITH 1` inside `reset_pilot_db_conn`; add all 4 `public.sync_*` tables into `_BUSINESS_CATALOG_FINGERPRINT_SQL`'s `WITH t(oid)` array AND include standalone `public.sync_settled_seq` in `--sequences--`; regenerate `business_catalog_fingerprint.txt`, `CANONICAL_BUSINESS_CATALOG_SHA256`, and `docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql`.
  - Pin the **entire** post-`0009` comparison bundle (`P6B_SQL`, `SCHEMA_SQL`, `CATALOG_FIXTURE`, and `qmt_pilot_db.py`) in `0009_apple_auth_and_outbox/rehearse.sh` and `.github/workflows/schema-smoke.yml` to `649d7efc`. Update fresh `schema.sql` table count assertion `10 -> 14` and wire `0010/rehearse.sh` + `sync_settled_pg_integration.py` into `schema-smoke.yml`.
  - `sync_settled_pg_integration.py` MUST verify fresh `schema.sql` matches migrated `0010` catalog byte-for-byte and exercise `push`, `pull`, and `DELETE /auth/account` under restricted non-superuser runtime role `kline_pilot_app`.
  - Sync `OpenAPI 1.8`, `m01-schema-versioning-contract.md`, `kline_trainer_modules_v1.4.md`, `.env.example`, backend guard tests, and strictly the 7 allowlisted iOS Solution B files (`"1.22" -> "1.23"`, `0009 -> 0010`).
