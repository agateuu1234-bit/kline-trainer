# WP-B4: Cross-Device Sync B-Path (Mutable State Stream, Drawing Carriers, Optimistic Locking & A/B Watermark) — Architecture & Design Spec (Rev 4)

- **Status**: Rev 5 for L3 Spec Review (`W3 — Full`, `L3 — Flagship`)
- **Work Package**: `WP-B4` (Final Core Backend Sync API Package)
- **Branch**: `feat/wp-b4-sync-state-stream` (branched from `origin/main` `1bf67157`, including PR #294 `WP-B3` @ `025e4fc804bb9b48259893098daf945affd6dc2c`)
- **Contract / Schema Targets**: `CONTRACT_VERSION = "1.24"` (`1.23 -> 1.24`), `OpenAPI = "1.9"` (`1.8 -> 1.9`, reconciled against `origin/main`), Migration `0011_sync_state_stream` (strictly 3 new tables + 1 standalone sequence + 3 incremental columns on `public.users`, making 17 app tables + 5 sequences total in `public` / 19 tables in `PILOT_REQUIRED_TABLES` / 18 tables in `PILOT_RESET_TABLES`).

---

## 1. Scope & Explicit Non-Goals

### 1.1 In-Scope Deliverables
1. **PostgreSQL Migration `0011_sync_state_stream` + `backend/sql/schema.sql`**:
   - Incremental `public.users` B-path columns (`sync_live_review_archives`, `sync_total_review_archives`, `state_seq_watermark`).
   - 1 standalone sequence: `public.sync_state_seq`.
   - Strictly 3 new tables (`public.sync_user_settings`, `public.sync_review_archives`, `public.sync_pending_states`).
2. **B-Path State API & Canonical Models**:
   - `GET /sync/state` (cross-stream A/B consistent snapshot pull under `REPEATABLE READ`, namespace filter, HMAC-bound cursor watermarks, deterministic resume boundary).
   - `PUT /sync/state/settings` (singleton user settings snapshot with optimistic locking; non-null payload).
   - `PUT /sync/state/review-archives/{archive_id}` (settled record drawing/review archive upsert & soft-tombstone clear with optimistic locking).
   - `PUT /sync/state/pending/{slot}` (`pending_training` | `pending_replay` live upsert & atomic clear (`payload: null`) with optimistic locking).
   - Operation-specific `409 Conflict` OpenAPI 3.0.x schemas, Swift-aligned `*LossyRaw` / `ReviewArchiveWrapper` fidelity & `U+0000` / `1e309` rejection, deterministic canonical JSONB byte accounting (`<= 524,288` bytes/row), and strict JWT auth (`legacy_compat` forbidden).
3. **Cross-Stream A/B Integration**:
   - Extend `sync_settled_repo.py` so A-path `epoch_delete` and `epoch_reset_empty` atomically clean matching `sync_review_archives` (hard-delete on `epoch_delete`) and clear live `sync_pending_states` (all 3 nullable columns -> `NULL`, `version += 1`, new `sync_state_seq`, advance `users.state_seq_watermark`) under explicit `WHERE user_id = $1`, preserving B-path fields across `_check_quotas` / `SyncUserCounters` and committing once per batch.
   - Extend `auth_repo.py` account deletion (`DELETE /auth/account`) to atomically delete all 3 B-path tables under `users FOR UPDATE`.
4. **Governance & Snapshot Chain**:
   - Sync `backend/sql/pilot_init.sh`, `backend/qmt_pilot_db.py`, `backend/tests/fixtures/business_catalog_fingerprint.txt`, `docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql`, `backend/publish_manifest.py`, `backend/openapi.yaml` (`1.9`), `backend/.env.example`, and test guards (`test_openapi.py`, `test_health.py`, `test_api_routes_hardening.py`, `test_publish_bundle.py`, `test_frozen_contract_texts.py`, `test_qmt_pilot_db.py`, `test_schema.py`, `fixtures/sync_settled_v1.json`, `sync_settled_pg_integration.py`).
   - Pin all post-0010 historical checks in `0010_sync_settled_stream/rehearse.sh` (including `schema.sql`, `p6b-schema-shape-check.sql`, `pilot_init.sh`, `pilot_schema.sql`, `qmt_pilot_db.py`, `business_catalog_fingerprint.txt`) and `.github/workflows/schema-smoke.yml` (`P6B_10_FWD`, `P6B_10_NEW`) to commit `025e4fc804bb9b48259893098daf945affd6dc2c` (keeping pre-0010 checks on `649d7efc89defc43f0b10eea3e38976e5955e3d7`); let `0011_sync_state_stream/rehearse.sh` own the HEAD 17-table + 5-sequence comparison.
   - M0.1 Solution B sync (`"1.23" -> "1.24"`) across `m01-schema-versioning-contract.md`, `kline_trainer_modules_v1.4.md`, backend tests, and **strictly the 7 authorized iOS files**.

### 1.2 Explicit Non-Goals (Hard Red Lines)
- **NO** edits to `backend/docker-compose.prod.yml`, `backend/DEPLOY_CLOUD.md`, `docs/runbooks/2026-08-24-qmt-nas-deployment.md`, or production/NAS deployment ops tests (deferred to `WP-B5`).
- **NO** iOS client sync UI or local SQLite sync engine (`WP-A12` / `WP-A13`).
- **NO** edits to iOS UI, rendering, trading/drawing engine, `.github/scripts/catalyst-*-baseline.txt`, `project.pbxproj`, or any iOS file outside the 7 Solution B files.
- **ZERO** new cash spend (local Docker / PostgreSQL 15.12 only).

---

## 2. Database Design (`0011_sync_state_stream`)

All DDL objects explicitly use the `public.` schema prefix.

### 2.1 `public.users` Incremental Columns
Added via `ALTER TABLE public.users ADD COLUMN ...`:
- `sync_live_review_archives BIGINT NOT NULL DEFAULT 0` (live rows where `deleted_at IS NULL`)
- `sync_total_review_archives BIGINT NOT NULL DEFAULT 0` (retained rows in `sync_review_archives` — live + soft-tombstoned; decremented only on hard delete via A-path cascade or account delete)
- `state_seq_watermark BIGINT NOT NULL DEFAULT 0`

*(No pending-slot active counter column is added to `users`; per-user pending slots are statically bounded to `{pending_training, pending_replay}`.)*

Constraints:
- `ck_users_sync_state_nonneg`: `sync_live_review_archives >= 0 AND sync_total_review_archives >= 0 AND state_seq_watermark >= 0`
- `ck_users_sync_archives_total_ge_live`: `sync_total_review_archives >= sync_live_review_archives`

### 2.2 Standalone Sequence
```sql
CREATE SEQUENCE public.sync_state_seq
    AS BIGINT
    START WITH 1
    INCREMENT BY 1
    MINVALUE 1
    NO MAXVALUE
    CACHE 1;
```

### 2.3 Three B-Path Tables

#### Table 1: `public.sync_user_settings`
- `user_id TEXT PRIMARY KEY REFERENCES public.users(user_id) ON DELETE CASCADE`
- `version BIGINT NOT NULL DEFAULT 1 CONSTRAINT ck_sync_user_settings_version CHECK (version >= 1)`
- `state_seq BIGINT NOT NULL CONSTRAINT ck_sync_user_settings_state_seq CHECK (state_seq >= 1)`
- `payload JSONB NOT NULL CONSTRAINT ck_sync_user_settings_payload_obj CHECK (jsonb_typeof(payload) = 'object')`
- `payload_bytes INTEGER NOT NULL CONSTRAINT ck_sync_user_settings_payload_bytes CHECK (payload_bytes > 0)`
- `updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()`
- Index: `idx_sync_user_settings_seq ON public.sync_user_settings (user_id, state_seq)`

#### Table 2: `public.sync_review_archives`
- `user_id TEXT NOT NULL REFERENCES public.users(user_id) ON DELETE CASCADE`
- `archive_id UUID NOT NULL` (matches settled record `record_id` UUID)
- `version BIGINT NOT NULL DEFAULT 1 CONSTRAINT ck_sync_review_archives_version CHECK (version >= 1)`
- `state_seq BIGINT NOT NULL CONSTRAINT ck_sync_review_archives_state_seq CHECK (state_seq >= 1)`
- `payload JSONB NULL`
- `payload_bytes INTEGER NOT NULL DEFAULT 0 CONSTRAINT ck_sync_review_archives_payload_bytes CHECK (payload_bytes >= 0)`
- `created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()`
- `updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()`
- `deleted_at TIMESTAMPTZ NULL`
- `PRIMARY KEY (user_id, archive_id)`
- `ck_sync_review_archives_tombstone_state`:
  `(deleted_at IS NULL AND payload IS NOT NULL AND jsonb_typeof(payload) = 'object' AND payload_bytes > 0) OR (deleted_at IS NOT NULL AND payload IS NULL AND payload_bytes = 0)`
- Index: `idx_sync_review_archives_user_seq ON public.sync_review_archives (user_id, state_seq, archive_id)`
- Partial index: `idx_sync_review_archives_live ON public.sync_review_archives (user_id, archive_id) WHERE deleted_at IS NULL`

#### Table 3: `public.sync_pending_states`
- `user_id TEXT NOT NULL REFERENCES public.users(user_id) ON DELETE CASCADE`
- `slot VARCHAR(32) NOT NULL CONSTRAINT ck_sync_pending_states_slot CHECK (slot IN ('pending_training', 'pending_replay'))`
- `version BIGINT NOT NULL DEFAULT 1 CONSTRAINT ck_sync_pending_states_version CHECK (version >= 1)`
- `state_seq BIGINT NOT NULL CONSTRAINT ck_sync_pending_states_state_seq CHECK (state_seq >= 1)`
- `payload JSONB NULL`
- `training_set_filename TEXT NULL`
- `training_set_schema_version INTEGER NULL`
- `payload_bytes INTEGER NOT NULL DEFAULT 0 CONSTRAINT ck_sync_pending_states_payload_bytes CHECK (payload_bytes >= 0)`
- `updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()`
- `PRIMARY KEY (user_id, slot)`
- `ck_sync_pending_states_triple`:
  ```sql
  (
      payload IS NULL
      AND training_set_filename IS NULL
      AND training_set_schema_version IS NULL
      AND payload_bytes = 0
  )
  OR (
      payload IS NOT NULL
      AND jsonb_typeof(payload) = 'object'
      AND training_set_filename IS NOT NULL
      AND length(training_set_filename) BETWEEN 5 AND 255
      AND training_set_filename = btrim(training_set_filename)
      AND training_set_schema_version IS NOT NULL
      AND training_set_schema_version >= 1
      AND payload_bytes > 0
  )
  ```
- Index: `idx_sync_pending_states_user_seq ON public.sync_pending_states (user_id, state_seq, slot)`

### 2.4 Migration, Rollback & Destructive Client Recovery Contract
- **`0011_sync_state_stream/forward.sql`**:
  1. Verifies exact `0010` baseline (all `0010` tables, `public.sync_settled_seq`, 15 `public.users` columns) and aborts if `0011` objects exist.
  2. Acquires `LOCK TABLE public.users IN ACCESS EXCLUSIVE MODE`, alters `public.users`, creates `public.sync_state_seq` and the 3 tables + indexes.
  3. Runs dynamic restricted-role `GRANT` loop (mirroring `0010/forward.sql:322-358`): grants `SELECT, INSERT, UPDATE, DELETE` on the 3 new tables and `USAGE, SELECT` on `public.sync_state_seq` to existing non-superuser roles holding DML privileges on `public.users` & `public.refresh_tokens`.
- **`0011_sync_state_stream/rollback.sql`**:
  1. Locks root-to-leaf:
     `LOCK TABLE public.users IN ACCESS EXCLUSIVE MODE; LOCK TABLE public.sync_user_settings IN ACCESS EXCLUSIVE MODE; LOCK TABLE public.sync_review_archives IN ACCESS EXCLUSIVE MODE; LOCK TABLE public.sync_pending_states IN ACCESS EXCLUSIVE MODE;`
  2. Fails closed (`RAISE EXCEPTION`) if any B-path table is non-empty OR any `users` row has non-zero B-path columns, UNLESS `pg_catalog.current_setting('kline.rollback_confirm', true) = 'ALLOW_DROP_POPULATED_SYNC_STATE'`.
  3. On confirmed populated rollback, computes summed per-user B-path `payload_bytes` across all 3 B tables and subtracts from `public.users.sync_payload_bytes` (`GREATEST(0, sync_payload_bytes - b_bytes)`) before dropping tables, `public.sync_state_seq`, and the 3 `users` columns.
- **Destructive Rollback Client Recovery Contract (`0011/README.md`)**:
  Like `0010/README.md`, executing a populated `0011` rollback + re-forward wipes B-path server tables and resets `sync_state_seq` to `1` (emitting NO tombstones for dropped rows). Offline-maintenance recovery requires clients to:
  1. Discard or explicitly reconcile/re-queue any unpushed local B-path edits (never blindly replay pre-rollback `expectedVersion > 0` writes against reset server state);
  2. Reset persisted B-path checkpoints (`since_state_seq = 0`, cached `cursor = null`, cached server entity `version = 0`);
  3. Execute a full B-path **replacement** bootstrap pull (`GET /sync/state?since_state_seq=0`) replacing local synchronized `review_archives`, pending slots, and settings (even if the replacement snapshot is empty).
- **`0011_sync_state_stream/rehearse.sh`**:
  - Validates pre-0011 baseline against pinned `POST_0010_SHA="025e4fc804bb9b48259893098daf945affd6dc2c"` (including `pilot_schema.sql`).
  - Runs forward -> unconfirmed fail-closed rollback on populated data -> confirmed populated rollback (verifying `users.sync_payload_bytes` reconciles back to A-path-only bytes and matches `025e4fc8` P6b) -> second forward -> restricted RW/RO role privileges -> fresh 17-table `schema.sql` vs `0010->0011` clean migrated catalog fingerprint byte-equality + `pilot_init.sh` `kline_pilot_app` grants.

---

## 3. Canonical DTOs, Swift Fidelity & Deterministic JSONB Byte Accounting

### 3.1 Strict Raw JSON Scanner & Single-Row Byte Guarantee
All B-path `PUT` handlers read `await request.body()` directly under `SyncBodyLimitMiddleware` (2 MiB HTTP envelope limit -> `413 payload_too_large`), bypassing FastAPI JSON parsing:
- Strict scanner (`strict_json_loads`):
  - Decodes strict UTF-8 and rejects trailing non-whitespace bytes;
  - Rejects `NaN`, `Infinity`, `-Infinity` (`422 validation_error`);
  - Rejects duplicate object keys *after* JSON string unescaping AND Unicode NFC normalization (`object_pairs_hook`), matching Swift `Set<String>` equality (`é` vs `e\u0301`);
  - Rejects lone UTF-16 surrogates (`\ud800`..`\udfff` unpaired) and any decoded `U+0000` (`\x00`) character in keys or strings BEFORE SQL;
  - Parses floats with `parse_float=Decimal` checking finite IEEE-754 bounds (`1e309` / overflow -> `422 validation_error`), normalizes `-0.0 -> 0.0`, and rejects any integer outside Swift signed 64-bit bounds `[-9223372036854775808, 9223372036854775807]`.
- **Two-Tier Deterministic JSONB Policy (Zero Representation Drift)**:
  - **Tier A — Canonicalized DTOs & Typed Config Strings**: Top-level DTO models use `extra="forbid"` with explicit ingress normalization and matching PG JSONB readback retypers (normalizing `-0.0 -> 0.0`). Typed complex config carriers (`drawingGlobalDefaultsRaw`, `chartIndicatorConfigRaw`, `periodPaneConfigRaw`, `periodPaneStateRaw`) are parsed, strictly validated for every required nested Swift structure (see §3.3), and canonicalized via `canonical_json_bytes_text` into normalized sorted-key UTF-8 strings BEFORE storage in PG JSONB.
  - **Tier B — Verbatim Opaque JSON Strings**: Forward-compatibility / lossy carriers (`lossyRaw` array element bytes, `unknownTopLevel[].key` & `unknownTopLevel[].rawValue`, optional `unknownFieldsRaw`, optional `reviewStateRaw`) are strictly validated (finite numbers, `Int64` ints, no `U+0000`, no lone surrogates, no NFC duplicate keys) and stored **verbatim without element/key re-serialization** as UTF-8 strings inside JSONB.
  - Because PG JSONB receives ONLY fixed-schema explicitly retyped fields + validated UTF-8 JSON strings (ZERO untyped bare `dict`/`Any` trees in JSONB), PG NEVER alters key order, scientific notation (`1e20` -> `100000000000000000000`), or `-0.0`. `canonical_text, byte_len = canonical_json_bytes_text(canonical_dict)` is **bit-exact** on `PUT`, `GET /sync/state`, and `409 Conflict` readback.
- **Single-Row Canonical Byte Limit**:
  - Default `settings.sync_state_max_row_bytes = 524288` (512 KiB). Evaluated strictly BEFORE quota deduction, row write, or `nextval('public.sync_state_seq')`. `524,288` bytes passes (with PG readback verifying exact `524,288` canonical byte equality on PUT/GET/409); `524,289` bytes fails cleanly with **`413 payload_too_large`** and zero row, quota, or sequence change (even with ample quota headroom).

### 3.2 Swift Fidelity Rules for Drawings (`lossyRaw`) & `ReviewArchiveWrapper`

#### Drawing Array Validator (`_validate_lossy_drawing_array_raw`)
Aligned 1-to-1 with `Models.swift:210-360`, `PendingLossyTests.swift:88-97`, and `LossyDrawingArray.swift:103-160`:
- `lossyRaw` MUST parse via the strict scanner as a JSON **top-level array** (`[...]`). Empty slots, malformed syntax, non-object elements, or `{}` fail with `422 validation_error`.
- Every element object MUST have a non-empty string `toolType`, preserved verbatim in exact element order without re-serializing valid elements (outer canonical wrapper joins raw validated element fragments cleanly as `"[elem0,elem1,...]"` with zero alteration of any element's bytes, key order, or numbers):
  - **Known `DrawingToolType` (13 cases)**: `horizontal`, `trend`, `channel`, `rect`, `polyline`, `golden`, `wave`, `cycle`, `fib`, `timeRuler`, `text`, `ray`, `time`:
    - Required fields & types:
      - `toolType`: string (known)
      - `anchors`: JSON array (may be `[]` empty per `Models.swift:305` / `PendingLossyTests.swift:88-97`) of `DrawingAnchor` objects: `{ period: str (may be "" per Models.swift:233-234), candleIndex: StrictInt (Int64), price: finite number }`
      - `isExtended`: strict `bool`
      - `panelPosition`: `StrictInt` (Int64)
    - Optional typed fields (`Optional[...]`, explicit JSON `null` OR key omission accepted per `Models.swift:309-338`, tolerating unknown future string values on enum fields):
      - `id`: **`Optional[str]` accepting ANY valid JSON string** (UUID, `"g1"`, `"legacy-idx-N"`, `""`, etc. — server leaves `"legacy-idx-N"` backfill to Swift `LossyDrawingArray.decode`)
      - `period`, `lineSubType`, `lineStyle`, `colorToken`, `labelMode`, `textColorToken`, `textForm`: `Optional[str]`
      - `thickness`, `fontSize`, `revealTick`: `Optional[StrictInt]` (Int64)
      - `locked`: `Optional[StrictBool]`
      - `text`: `Optional[str]`
      - `tailAnchor`: `Optional[DrawingAnchor]`
    - Extra unknown keys on known elements are tolerated verbatim without re-serialization.
  - **Unknown future `toolType`**: any non-empty string NOT in the 13 known cases inside an object passing strict JSON rules (finite numbers, no `U+0000`, no duplicate keys, no lone surrogates, no Int64 overflow) is preserved verbatim. Objects missing `toolType` or with empty/non-string `toolType` are rejected (`422`).
- Identical validator `_validate_lossy_drawing_array_raw` enforces all 4 carriers (`working.lossyRaw`, `saved.lossyRaw`, `pending_training.lossyRaw`, `pending_replay.lossyRaw`).

#### `ReviewArchiveWrapper` `unknownTopLevel` Validator
Aligned 1-to-1 with `ReviewArchiveWrapper.swift:209-240, 309-329`:
- Both `working.unknownTopLevel` and `saved.unknownTopLevel` accept optional `list[UnknownTopLevelEntry]` (default `[]` when omitted, always emitted on readback): `{ "key": str, "rawValue": str }`.
- `key` holds the raw **escaped JSON string body (without outer quotes)** — empty `""` is allowed and escape spellings such as `\u0066uture` are preserved verbatim.
- Validation per entry:
  1. Construct `f'"{key}"'` and parse with strict scanner as a single JSON string (rejects unescaped quotes/control chars, lone surrogates, invalid escapes, or decoded `U+0000`).
  2. Compute `nfc_key = unicodedata.normalize("NFC", decoded_key)` (matching Swift `Set<String>` canonical Unicode equality on `é` vs `e\u0301`) to reject collisions against `{"drawings", "hiddenIds"}` and duplicate keys (`422 validation_error`).
  3. Validate `rawValue` with strict JSON value scanner (single complete JSON value, finite numbers, Int64-bounded ints, no `U+0000`, no lone surrogates, no duplicate nested keys -> `422`), preserving `rawValue` verbatim in entry order.

### 3.3 B-Path Canonical Resource Payloads (`extra="forbid"`)

1. **`SettingsPayload` (`PUT /sync/state/settings`, always non-null)**:
   Aligned with `AppSettings.swift`, `SettingsDAOImpl.swift`, `CandleGlyphStyle.swift`, `SubChartBarStyle.swift`, `ChartIndicatorConfig+Coding.swift`, `DrawingGlobalDefaults.swift`, `PeriodPaneConfig.swift`, `AppChartSkin.swift`, `CopySanitizationMode.swift` (excluding device-local `backendBaseURL` and epoch-derived `totalCapital`):
   - `commissionRate`: finite float `>= 0`
   - `minCommissionEnabled`: strict `bool`
   - `displayMode`: `'system' | 'light' | 'dark'`
   - `initialCapital`: finite float in `[10_000.0, 100_000_000.0]`
   - `candleGlyphStyle`: all 19 Swift cases (`allSolid`, `hollowUpSolidDown`, `allHollow`, `bodyOnlyNoWick`, `ohlcBar`, `heikinAshi`, `tightWaterfallBlocks`, `roundedCapsule`, `dumbbell`, `ellipseBubble`, `soft3DCylinder`, `stepRibbonBlocks`, `extremeEnvelope`, `openCloseRibbon`, `closeLineExtremeDots`, `ecgPathLine`, `statisticalErrorBar`, `horizontalDash`, `directionalChevron`)
   - `subChartBarStyle`: all 7 Swift cases (`classicBars`, `tightGaplessBars`, `gaplessStepArea`, `continuousMountain`, `symmetricZeroWave`, `compactHeatmapStrip`, `lollipopPins`)
   - `chartSkin`: `'normal' | 'biReport' | 'grafana' | 'inkPaper'`
   - `copySanitizationMode`: `'colorsOnly' | 'neutralTerms'`
   - **Typed + Canonicalized Nested Config Carriers** (parsed via strict JSON scanner, strictly schema-validated & normalized/canonicalized with `canonical_json_bytes_text` to sorted UTF-8 strings):
     - `drawingGlobalDefaultsRaw`: `{ version: StrictInt >= 1, snapEnabled: bool, snapTargets: {high: bool, low: bool, open: bool, close: bool}, loupeMagnification: FiniteFloat > 0, continuousDrawingEnabled: bool, geometricStyles: dict[toolStr -> {lineSubType: str, lineStyle: str, thickness: StrictInt(1..5), colorToken: str, labelMode: str}], textStyle: {fontSize: StrictInt >= 1, textColorToken: str, textForm: str} }`
     - `chartIndicatorConfigRaw`: matches `ChartIndicatorConfig+Coding.swift` & `ChartIndicatorConfig.swift`:
       - `main`: validated object matching `MainChartIndicatorStorage` (`nakedMode: bool`, `mainOrder: list[str]`, group slot arrays `maLines`/`emaLines`/`wmaLines`/`temaLines`/`hmaLines`, and overlay objects `boll`/`bbi`/`sar`/`superTrend`/`kc`/`dc`/`env`/`vwap` — NO `selectedType` field)
       - `subChartSlots`: array of **4** `SubChartSlotConfig` objects (`{ items: list[str] }`, where elements are non-empty `SubChartIndicatorType` raw strings such as `"vol"`, `"macd"`)
       - `subChart1`, `subChart2`: strings matching slot 0 / slot 1 head item, defaulting to `"none"` when that slot's `items` is empty
       - `subChartParams`: object of sub-indicator parameter objects (`vol`, `macd`, ..., `emv`) strictly scanned (finite numbers, `Int64` ints, bools/strings, zero `U+0000` / overflow)
     - `periodPaneConfigRaw`: `{ schemaVersion: StrictInt >= 1, enabledOrder: list[str] (len >= 2), defaultPaneMode: 'dual' | 'single', defaultDualPair: {upper: str, lower: str}, defaultSinglePeriod: str }`
   - **Verbatim Opaque Bag**:
     - `unknownFieldsRaw`: `Optional[str]` (strict JSON object string for future keys, stored verbatim).

2. **`ReviewArchivePayload` (`PUT /sync/state/review-archives/{archive_id}`)**:
   - Path `archive_id`: canonical lowercase UUID referencing settled `record_id`.
   - Body `payload` (when non-null):
     - `working`: `Optional[{ stepTick: StrictInt (>= 0), lossyRaw: str, hiddenIds: list[str], unknownTopLevel: list[UnknownTopLevelEntry] (default []) }]`
     - `saved`: `Optional[{ lossyRaw: str, hiddenIds: list[str], unknownTopLevel: list[UnknownTopLevelEntry] (default []) }]`
     - `reviewStateRaw`: `Optional[str]` (strict JSON object string, stored verbatim)
   - Invariant: at least one of `working` or `saved` MUST be non-null when `payload` is non-null.
   - **Referential Precondition (Zero Orphan Invariant)**: Mirroring Swift `review_archive.record_id -> training_records(id) ON DELETE CASCADE`, live `PUT /sync/state/review-archives/{archive_id}` requires settled `(user_id, archive_id)` in `public.sync_training_records` (`409 settled_record_deleted` if tombstoned, `409 settled_record_not_found` if not yet synced).

3. **`PendingStatePayload` (`PUT /sync/state/pending/{slot}`)**:
   - Path `slot`: `'pending_training' | 'pending_replay'`. Discriminated strictly by `slot`.
   - Shared validated fields:
     - `trainingSetFilename`: `5..255` chars, `value == value.strip()`, no `/`, `\` or `..`, not starting `.staging-`, ends `.zip` or `.sqlite` with non-empty stem, no control chars.
     - `trainingSetSchemaVersion`: `StrictInt` in `[1, INT32_MAX]`.
     - `globalTickIndex`: `StrictInt` in `[0, INT64_MAX]`.
     - `upperPeriod`, `lowerPeriod`: valid `Period`.
     - `positionData`: strict non-empty base64 string.
     - `cashBalance`: finite float `>= 0`.
     - `feeSnapshot`: `FeeSnapshotPayload`.
     - `tradeOperations`: `list[TradeOperation]`.
     - `lossyRaw`: validated via `_validate_lossy_drawing_array_raw` (verbatim element carrier).
     - `startedAt`: `StrictInt` in `[0, INT64_MAX]`.
     - `accumulatedCapital`: finite float `> 0`.
     - `drawdown`: **`{ peakCapital: FiniteFloat >= 0, maxDrawdown: FiniteFloat >= 0 }`** matching `AppState.swift:127-144` verbatim.
     - `drawingDefaultStyle`: `Optional[{ lineSubType, lineStyle, thickness: StrictInt in [1, 5], colorToken, labelMode }]` matching `DrawingEnums.swift`.
     - **Typed + Canonicalized `periodPaneStateRaw`**: `Optional[str]` validated against `SessionPeriodState.swift:42-58` requiring **ALL 4 fields**: `{ periodOrder: list[Period] (non-empty), paneMode: {kind: 'dual'} | {kind: 'single', panel: 'upper'|'lower'}, activePanel: 'upper'|'lower', singlePaneReturnSide: 'upper'|'lower' }`, canonicalized via `canonical_json_bytes_text`.
     - `unknownFieldsRaw`: `Optional[str]` (strict JSON object string, stored verbatim).
   - Slot-specific fields:
     - `pending_training`: `sessionKey` (non-empty `str`), `epochClientId` (`Optional[CanonicalUUID]`), `epochRevision` (`Optional[StrictInt >= 1]`, null iff `epochClientId` is null). Live write when `epochClientId` present: checks `sync_deleted_identities` (`409 settled_record_deleted`), `sync_training_epochs` missing (`409 epoch_not_found`), not `'active'` (`409 epoch_not_active`), revision mismatch (`409 stale_epoch_revision`).
     - `pending_replay`: `recordClientId: CanonicalUUID` (required). Live write: checks `sync_deleted_identities` (`409 settled_record_deleted`) and `sync_training_records` missing (`409 settled_record_not_found`).

---

## 4. Exhaustive State Transitions & Optimistic Locking (`409`)

Every `PUT` runs in a transaction acquiring `SELECT ... FROM public.users WHERE user_id = $1 FOR UPDATE` first. Note: EVERY row mutation (`INSERT` or `UPDATE`) MUST allocate `new_seq = nextval('public.sync_state_seq')`, increment `version` (`1` on insert, `v + 1` on update), write `state_seq = new_seq`, and advance `users.state_seq_watermark = GREATEST(state_seq_watermark, new_seq)`. Every byte/archive quota check runs strictly BEFORE `nextval` (`409 sync_quota_exceeded` / `413 payload_too_large` leave sequence, counters, and rows untouched).

### 4.1 `PUT /sync/state/settings` (States: `absent` | `live`; `payload` non-null)
- `absent`: `expectedVersion == 0` -> check byte quota -> allocate `new_seq` -> insert `version = 1`, `sync_payload_bytes += new_bytes`, advance watermark -> `200 OK`. `expectedVersion != 0` -> `409 version_conflict` (`currentVersion: 0, current: null`).
- `live (v)`: `expectedVersion == v` -> check `delta_bytes` quota -> allocate `new_seq` -> update `version = v + 1`, `sync_payload_bytes += delta_bytes`, advance watermark -> `200 OK`. `expectedVersion != v` -> `409 version_conflict` (`currentVersion: v, current: <SyncSettingsItem>`).

### 4.2 `PUT /sync/state/review-archives/{archive_id}` (States: `absent` | `live` | `tombstoned`)
- **`payload is None` (Clear / Tombstone)**:
  - `absent`: if `(user_id, 'record', archive_id)` in `sync_deleted_identities` -> `200 OK` no-op (`version: 0, stateSeq: null, payload: null, changed: false`, NO insert/seq); else if `expectedVersion == 0` -> `200 OK` no-op; else -> `409 version_conflict` (`0, null`).
  - `live (v)`: if `expectedVersion != v` -> `409 version_conflict` (`v`, live `<SyncReviewArchiveItem>`); else allocate `new_seq` -> update `version = v + 1, deleted_at = NOW(), payload = NULL, payload_bytes = 0`, `sync_payload_bytes -= old_bytes`, `sync_live_review_archives -= 1` (`total` unchanged), advance watermark -> `200 OK`.
  - `tombstoned (v)`: if `expectedVersion in (v, v - 1)` -> idempotent `200 OK` returning current tombstoned snapshot (`version: v, stateSeq: row.state_seq, payload: null, deletedAt: row.deleted_at, changed: false`, NO version bump, NO `nextval`); else -> `409 version_conflict` (`v`, tombstoned `<SyncReviewArchiveItem>`).
- **`payload is not None` (Live Upsert)**:
  - Run settled precondition FIRST: in `sync_deleted_identities` -> `409 settled_record_deleted`; missing in `sync_training_records` -> `409 settled_record_not_found` (returning `currentVersion = row.version if row else 0`, `current = row_snapshot_or_null`).
  - `absent`: `expectedVersion != 0` -> `409 version_conflict` (`0, null`); else check `bytes`, `live + 1 <= max_live`, `total + 1 <= max_total` -> allocate `new_seq` -> insert `version = 1`, `live += 1, total += 1, bytes += new_bytes`, advance watermark -> `200 OK`.
  - `live (v)`: `expectedVersion != v` -> `409 version_conflict` (`v`, live `current`); else check `delta_bytes` -> allocate `new_seq` -> update `version = v + 1`, `bytes += delta_bytes`, advance watermark -> `200 OK`.
  - `tombstoned (v)`: `expectedVersion != v` -> `409 version_conflict` (`v`, tombstoned `current`); else check `bytes` & `live + 1 <= max_live` -> allocate `new_seq` -> reactivate (`deleted_at = NULL`, `version = v + 1`, `live += 1`, `total` unchanged!), `bytes += new_bytes`, advance watermark -> `200 OK`.

### 4.3 `PUT /sync/state/pending/{slot}` (States: `absent` | `live` | `cleared`)
- **`payload is None` (Clear)**:
  - `absent`: `expectedVersion == 0` -> `200 OK` no-op (`version: 0, stateSeq: null, payload: null, trainingSetFilename: null, trainingSetSchemaVersion: null, changed: false`, NO insert/seq); `expectedVersion > 0` -> `409 version_conflict` (`0, null`).
  - `live (v)`: `expectedVersion != v` -> `409 version_conflict` (`v`, live `<SyncPendingStateItem>`); else allocate `new_seq` -> update `version = v + 1, state_seq = new_seq, payload = NULL, training_set_filename = NULL, training_set_schema_version = NULL, payload_bytes = 0`, `sync_payload_bytes -= old_bytes`, advance watermark -> `200 OK`.
  - `cleared (v)`: if `expectedVersion in (v, v - 1)` -> idempotent `200 OK` returning current cleared snapshot (`version: v, stateSeq: row.state_seq, payload: null, ..., changed: false`, NO version bump, NO `nextval`); else -> `409 version_conflict` (`v`, cleared `<SyncPendingStateItem>`).
- **`payload is not None` (Live Upsert)**:
  - Run slot settled precondition FIRST (`pending_replay`: `recordClientId` tombstoned -> `409 settled_record_deleted`, missing -> `409 settled_record_not_found`; `pending_training` with `epochClientId`: tombstoned -> `409 settled_record_deleted`, missing -> `409 epoch_not_found`, archived -> `409 epoch_not_active`, revision mismatch -> `409 stale_epoch_revision`; response carries `currentVersion = row.version if row else 0`, `current = row_snapshot_or_null`).
  - `absent`: `expectedVersion != 0` -> `409 version_conflict` (`0, null`); else check `bytes <= max` -> allocate `new_seq` -> insert `version = 1`, `state_seq = new_seq`, populate all 3 columns (`payload`, `training_set_filename`, `training_set_schema_version`), `bytes += new_bytes`, advance watermark -> `200 OK`.
  - `live (v)`: `expectedVersion != v` -> `409 version_conflict` (`v`, live `current`); else check `delta_bytes` -> allocate `new_seq` -> update `version = v + 1`, `state_seq = new_seq`, update all 3 columns, `bytes += delta_bytes`, advance watermark -> `200 OK`.
  - `cleared (v)`: `expectedVersion != v` -> `409 version_conflict` (`v`, cleared `current`); else check `bytes` -> allocate `new_seq` -> update `version = v + 1`, `state_seq = new_seq`, repopulate all 3 columns, `bytes += new_bytes`, advance watermark -> `200 OK`.

---

## 5. A/B Cross-Stream Cascade, Quotas & Account Deletion

### 5.1 Single Locked Projection & Cascade in `sync_settled_repo.py`
- Extend `SyncUserCounters` with `sync_live_review_archives: int = 0`, `sync_total_review_archives: int = 0`, `state_seq_watermark: int = 0`.
- **Update `_check_quotas` so EVERY call ALWAYS preserves all 3 B-path fields on `projected` AND verifies non-negativity + `sync_total_review_archives >= sync_live_review_archives`!**
- **In `_pg_epoch_delete` (and `_mem_epoch_delete`)** (`WHERE user_id = $1` on every SQL statement):
  1. Delete settled ops/records (`DELETE FROM sync_trade_operations ... RETURNING`, `DELETE FROM sync_training_records WHERE user_id = $1 AND epoch_id = $2::uuid RETURNING record_id, payload_bytes`); build UUID list + lowercase text list.
  2. **Inspect** (do NOT mutate or call `nextval` yet) matching `public.sync_review_archives` (`SELECT archive_id, payload_bytes, (deleted_at IS NULL) AS was_live FROM public.sync_review_archives WHERE user_id = $1 AND archive_id = ANY($2::uuid[])`) and matching live `public.sync_pending_states` (`SELECT slot, payload_bytes FROM public.sync_pending_states WHERE user_id = $1 AND ((slot = 'pending_training' AND payload IS NOT NULL AND payload->>'epochClientId' = $2) OR (slot = 'pending_replay' AND payload IS NOT NULL AND payload->>'recordClientId' = ANY($3::text[])))`).
  3. Fold ALL A + B deltas (`del_bytes = settled_bytes + archive_bytes + pending_bytes`, `delta_live_archives`, `delta_total_archives`, etc.) into `_check_quotas(...)` FIRST BEFORE allocating either `sync_settled_seq` (`seq`) OR `sync_state_seq` (`b_seq`) or clearing B rows!
  4. Only after `_check_quotas` succeeds: allocate A `seq`, insert A tombstones, hard-delete matching `public.sync_review_archives` (`WHERE user_id = $1 AND archive_id = ANY($2::uuid[])`), allocate `b_seq = nextval('public.sync_state_seq')` per matched live pending slot, clear all 3 nullable columns + `payload_bytes = 0` (`version = version + 1, state_seq = b_seq, updated_at = NOW()`), advance `next_counters.state_seq_watermark = max(...)`, and write ALL 11 columns in the single batch-end `UPDATE public.users` statement.
- **In `_pg_epoch_reset_empty` (and `_mem_epoch_reset_empty`)**:
  1. Verify active empty epoch + CAS (`revision -> new_rev`).
  2. Inspect matching live `pending_training` slot (`WHERE user_id = $1 AND slot = 'pending_training' AND payload IS NOT NULL AND payload->>'epochClientId' = $2`) to read `old_pending_bytes` (without allocating any sequence yet!).
  3. Run `_check_quotas(counters, settings, delta_bytes=(new_epoch_bytes - old_epoch_bytes) - old_pending_bytes)` BEFORE ANY sequence allocation (`sync_settled_seq` or `sync_state_seq`).
  4. Allocate A `seq`, update `sync_training_epochs`; if live matching `pending_training` existed, allocate `b_seq = nextval('public.sync_state_seq')`, clear all 3 nullable cols + `payload_bytes = 0`, set `version = version + 1`, `state_seq = b_seq`, and advance `next_counters.state_seq_watermark = max(next_counters.state_seq_watermark, b_seq)`. Persist once at batch commit.

### 5.2 Account Deletion (`auth_repo.py`) & Auth Boundary
- Inside `delete_user_account_and_enqueue_apple_revocations` (under `users FOR UPDATE`), delete `sync_pending_states`, `sync_review_archives`, `sync_user_settings` (`WHERE user_id = $1`) before `DELETE FROM public.users` (mirrored in `InMemoryAuthRepository`).
- All `/sync/state*` routes require `auth_routes._require_managed_user`; `legacy_compat` fails closed with `401 unauthorized`.

---

## 6. Cross-Stream Consistent Watermark Protocol (`GET /sync/state`)

### 6.1 Query Parameters & Execution Precedence (`422` BEFORE `409`)
- `_require_managed_user` validates JWT/active account first (`401`/`503`).
- Inside handler, ALL `422` validations run **BEFORE** opening snapshot transaction / checking sync watermarks:
  - Allowed query keys: `since_state_seq`, `limit`, `namespaces`, `at_settled_seq`, `max_state_seq`, `cursor` (unknown -> `422`).
  - Only `namespaces` may repeat; duplicate single-value parameters -> `422`.
  - `since_state_seq`: `[0, INT64_MAX]`, default `0`; `limit`: `[1, settings.sync_max_pull_limit]`, default `min(100, settings.sync_max_pull_limit)`.
  - `namespaces`: omitted -> all 3 (`["pending_states", "review_archives", "settings"]`); present -> comma/multi-param deduplicated subset; empty string, empty element (`settings,,`), or invalid namespace -> `422`.
  - `at_settled_seq`, `max_state_seq`: optional `[0, INT64_MAX]`.
  - `cursor`: **HMAC-SHA256 signed base64url token** bound to authenticated `user_id` encoding `{v: 1, uid: user_id, sinceStateSeq, maxStateSeq, atSettledSeq, namespaces, stage, lastStateSeq, lastKey}` (HMAC key from `settings.sync_cursor_hmac_secret` or derived deterministically from `settings.auth_jwt_secret`). Reject (`422`) on bad HMAC, bad JSON, missing/invalid `stage` (must be in `cursor.namespaces`), bad `lastKey` for `stage` (`'settings'` -> `'settings'`, `'pending_states'` -> `'pending_training'|'pending_replay'`, `'review_archives'` -> canonical lowercase UUID), or mismatch against query `since_state_seq`, sorted `namespaces`, or supplied `max_state_seq`/`at_settled_seq`.

### 6.2 Atomic MVCC Snapshot (`REPEATABLE READ`), Resume Predicate & Watermarks
Execute the entire read inside `conn.transaction(isolation="repeatable_read")` (or lock/snapshot parity in `InMemorySyncStateRepository`):
1. Read `A_wm = user.settled_seq_watermark`, `B_wm = user.state_seq_watermark`.
2. **Page 1 (`cursor` absent)**:
   - If `at_settled_seq` supplied and `!= A_wm` -> **`409 snapshot_expired`**.
   - If `max_state_seq` supplied and `B_wm > max_state_seq` -> **`409 snapshot_expired`**.
   - `snapshot_max_seq = B_wm`, `snapshot_settled_seq = A_wm`.
3. **Page 2+ (`cursor` present)**:
   - Verify **`A_wm == cursor.atSettledSeq` AND `B_wm == cursor.maxStateSeq`**; else **`409 snapshot_expired`**.
   - `snapshot_max_seq = cursor.maxStateSeq`, `snapshot_settled_seq = cursor.atSettledSeq`.
4. **Deterministic Ordering & Resume Predicate**:
   - Fixed canonical stage order over selected `namespaces`: `("settings", "pending_states", "review_archives")`.
   - For stage `s`:
     - If `cursor` present and `s < cursor.stage`: skip `s`.
     - Base window predicate: `state_seq > since_state_seq AND state_seq <= snapshot_max_seq`.
     - If `cursor` present and `s == cursor.stage`: also require `(state_seq, key) > (cursor.lastStateSeq, cursor.lastKey)` where `key` is `'settings'`, `slot`, or `archive_id::text`.
   - Fetch up to `limit + 1` rows across selected stages in canonical `(stage, state_seq, key)` order. If more than `limit` exist: `hasMore = True`, trim to `limit`, encode `nextCursor` from the `limit`-th emitted item's `(stage, state_seq, key)`.
   - `latestStateSeq = B_wm`; `settledSeqWatermark = A_wm`; `snapshotMaxStateSeq = snapshot_max_seq`.
   - `commitStateSeq`: **`null`** if `hasMore == True` OR partial `namespaces` (< 3); **`max(since_state_seq, snapshot_max_seq)`** when `hasMore == False` AND all 3 `namespaces` selected.
5. **Client A-Before-B Rule**: Pull `/sync/settled/pull` to `has_more == false`, apply deletions locally, and pass settled watermark as `at_settled_seq` on `GET /sync/state`.

---

## 7. OpenAPI `1.9`, Config, Snapshot Chain & M0.1 Matrix

1. **Config & `.env.example`**:
   - Add `SYNC_STATE_MAX_ROW_BYTES` (`524_288`, `[65_536, 1_048_576]`), `SYNC_MAX_LIVE_REVIEW_ARCHIVES` (`20_000`, `[1, 1_000_000]`), `SYNC_MAX_TOTAL_REVIEW_ARCHIVES` (`50_000`, `[1, 5_000_000]`) in `config.py`, `.env.example`, `test_env_example_coverage.py`.
2. **OpenAPI `1.9` (`backend/openapi.yaml`)**:
   - Bump `info.version` `"1.8" -> "1.9"`. Keep `SyncErrorResponse` (`additionalProperties: false`, includes `sync_quota_exceeded`).
   - Exact OpenAPI 3.0.x operation schemas (`409` responses isolate `sync_quota_exceeded` into `SyncQuotaExceededErrorResponse` (`type: object, additionalProperties: false, required: [error], properties: { error: { type: string, enum: [sync_quota_exceeded] } }`) alongside concrete disjoint conflict schemas with `additionalProperties: false`, required `currentVersion`, nullable `current`):
     - `SyncStateSnapshotExpiredResponse`: required `{error: enum['snapshot_expired'], settledSeqWatermark: int64, stateSeqWatermark: int64}`
     - `SyncStateSettingsConflictResponse`: required `{error: enum['version_conflict'], currentVersion: int64, current: SyncSettingsItem|null}`
     - `SyncStateArchiveConflictResponse`: required `{error: enum['version_conflict','settled_record_deleted','settled_record_not_found'], currentVersion: int64, current: SyncReviewArchiveItem|null}`
     - `SyncStatePendingConflictResponse`: required `{error: enum['version_conflict','settled_record_deleted','settled_record_not_found','epoch_not_found','epoch_not_active','stale_epoch_revision'], currentVersion: int64, current: SyncPendingStateItem|null}`
     - Endpoint mappings:
       - `GET /sync/state`: `200`, `401`, `409 (SyncStateSnapshotExpiredResponse)`, `422`, `429`, `500`, `503`.
       - `PUT /sync/state/settings`: `200`, `401`, `409 (oneOf: [SyncStateSettingsConflictResponse, SyncQuotaExceededErrorResponse])`, `413`, `422`, `429`, `500`, `503`.
       - `PUT /sync/state/review-archives/{archive_id}`: `200`, `401`, `409 (oneOf: [SyncStateArchiveConflictResponse, SyncQuotaExceededErrorResponse])`, `413`, `422`, `429`, `500`, `503`.
       - `PUT /sync/state/pending/{slot}`: `200`, `401`, `409 (oneOf: [SyncStatePendingConflictResponse, SyncQuotaExceededErrorResponse])`, `413`, `422`, `429`, `500`, `503`.
3. **Startup, Snapshot Chain & Historical Pinning**:
   - `backend/app/main.py`: `version="1.9"`, check `0011` tables + `sync_state_seq` in `lifespan`, structured `SyncError.extra` JSON serialization, wire `sync_state_routes`.
   - Update `backend/sql/schema.sql`, `backend/sql/pilot_init.sh`, `backend/qmt_pilot_db.py` (`CONTRACT_VERSION = "1.24"`, 19 `PILOT_REQUIRED_TABLES`, 18 `PILOT_RESET_TABLES`, 17 app tables + 5 sequences, reset `sync_state_seq`), `backend/tests/fixtures/business_catalog_fingerprint.txt`, `docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql`, `backend/publish_manifest.py`.
   - Pin ALL post-0010 historical checks in `0010_sync_settled_stream/rehearse.sh` (`schema.sql`, `p6b-schema-shape-check.sql`, `pilot_init.sh`, `pilot_schema.sql`, `qmt_pilot_db.py`, `business_catalog_fingerprint.txt`) and `.github/workflows/schema-smoke.yml` (`P6B_10_FWD`, `P6B_10_NEW`) to commit `025e4fc804bb9b48259893098daf945affd6dc2c` (keeping pre-0010 on `649d7efc89defc43f0b10eea3e38976e5955e3d7`).
   - Upgrade `backend/tests/sync_settled_pg_integration.py` `_temp_pg_db` (`fresh` restricted grants for B tables/`sync_state_seq` + `migrated` `0009 -> 0010 -> 0011`) to remain consistent with HEAD `qmt_pilot_db.py`, update `.github/workflows/schema-smoke.yml` fresh table count `14 -> 17`, add `kt_mig_0011_rehearsal`, and run `sync_state_pg_integration.py` in CI.
4. **M0.1 Solution B Sync & Version Guards (`"1.23" -> "1.24"`, `"1.8" -> "1.9"`)**:
   - Sync `docs/governance/m01-schema-versioning-contract.md`, `kline_trainer_modules_v1.4.md`, `backend/tests/fixtures/sync_settled_v1.json`, `backend/tests/test_openapi.py`, `backend/tests/test_health.py`, `backend/tests/test_api_routes_hardening.py`, `backend/tests/test_publish_bundle.py`, `backend/tests/test_frozen_contract_texts.py`, `backend/tests/test_qmt_pilot_db.py`, `backend/tests/test_schema.py`, and **strictly the 7 authorized iOS files**.
