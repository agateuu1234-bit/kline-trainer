# WP-B1 Design Specification: Email Auth Core, Bounded Scrypt, Refresh Families, Atomic Account Deletion & `0008_auth_core`

- **Status**: Draft v4 (Addressing L3 Spec Review Round 3 Findings)
- **Work Package**: `WP-B1` (Track 2)
- **Branch**: `feat/wp-b1-auth-core` (off `origin/main` review/merge base `e82d4823`; pre-`WP-B5` Cloud/NAS release source remains commit `9c6069c9`)
- **Contract Version**: M0.1 Solution B `"1.20" -> "1.21"`, OpenAPI `3.0.3` `info.version = "1.6"`, FastAPI `app.version = "1.6"`
- **Migration**: `backend/sql/migrations/0008_auth_core/` (2 new tables, 0 new sequences)

---

## 1. Scope & Explicit Non-Goals

### 1.1 In Scope
1. Email + password registration, login, session inspection (`GET /auth/me`), opaque Refresh Token family rotation & reuse-first revocation (`POST /auth/refresh`, `POST /auth/logout`), and bodyless local atomic account deletion (`DELETE /auth/account`, backed by recent `auth_time` re-authentication and `X-Confirm-Account-Deletion: DELETE` header) supporting App Store 5.1.1(v) baseline.
2. Bounded `hashlib.scrypt` admission pool (`backend/app/scrypt_pool.py`) using Python standard library only (`hmac.compare_digest`, `secrets`), non-blocking event loop, executed strictly outside DB transactions/locks.
3. Reuse `P0-2` HS256 Access Token (`backend/app/auth.py`) with `token_use="access"` and `auth_time`, preserving `P0-2` non-managed `sub` JWTs, `AUTH_MODE=legacy_compat`, and `ALLOW_LEGACY_GET_META=true`.
4. Database migration `0008_auth_core` (`public.users`, `public.refresh_tokens`, 0 sequences) + DDL snapshot chain (`schema.sql`, `pilot_init.sh`, `qmt_pilot_db.py`, P6b runbook SQL, `business_catalog_fingerprint.txt`) + M0.1 Solution B `"1.20" -> "1.21"` sync (docs, backend tests, and strictly 7 allowlisted iOS files).
5. Local `backend/docker-compose.yml` & `.env.example` hardening, cohesive `0007` pinning to `9c6069c9` in `0007/rehearse.sh` & `.github/workflows/schema-smoke.yml`, and local Docker PG 15.12 verification.

### 1.2 Explicit Non-Goals (Hard Boundaries)
- **No `WP-B2`**: No Sign in with Apple, Apple JWKS, `user_identities`, `apple_auth_challenges`, `apple_revocation_outbox`, or `cryptography` dependency.
- **No `WP-B3` / `WP-B4`**: No `sync_*` tables or columns (`sync_settled_seq`, `sync_state_seq`, quota columns on `users`), no `/sync/*` endpoints.
- **No `WP-B5` / Production / NAS**: **NEVER** modify `backend/docker-compose.prod.yml`, `backend/DEPLOY_CLOUD.md`, `docs/runbooks/2026-08-24-qmt-nas-deployment.md`, `backend/sql/migrations/0007_multi_tenant_user_training_sets/README.md`, or production/NAS test sections. Notice that `9c6069c9` (`P0-2` release source) and `e82d4823` (`WP-B1` branch review/merge base) are distinct refs, and unchanged NAS P4 / Cloud runbooks build and copy from the checked-out worktree `HEAD`. Therefore, until `WP-B5` updates those deployment docs/compose files, operators MUST verify the release checkout ref is pinned to `9c6069c9` before any Cloud build or NAS sync (no changes to frozen `WP-B5` deployment files).
- **Zero New Spend & Zero New Dependencies**: `$0.00` cash spend; no changes to `backend/requirements*.txt`.
- **Track 1 (`WP-A1`) Boundary**: **NEVER** edit iOS UI, rendering, drawing, engine, `.github/scripts/catalyst-*-baseline.txt`, or `project.pbxproj`; edit **ONLY** the 7 fixed Solution B files (§4.2).
- **Never** merge or inherit verdicts from frozen branches `feat/wp-a-p0-3a-core` or `feat/p0-3a-auth-and-cross-device-sync-backend`.

---

## 2. Database Contract (`0008_auth_core`)

All tables, indexes, and SQL statements explicitly qualify `public.`. Total application business tables increase from `5` to `7`; new sequences = `0`.

### 2.1 New Tables

1. **`public.users`**:
   - `user_id TEXT PRIMARY KEY` (`CONSTRAINT ck_users_user_id CHECK (user_id ~ '^usr_[0-9a-f]{32}$')`)
   - `email TEXT NOT NULL` (`CONSTRAINT ck_users_email_normalized CHECK (email = lower(btrim(email)) AND length(email) BETWEEN 3 AND 254 AND position('@' IN email) > 1)`)
   - `password_hash TEXT NOT NULL` (`CONSTRAINT ck_users_password_hash_nonempty CHECK (length(password_hash) > 0)`)
   - `display_name TEXT NULL` (`CONSTRAINT ck_users_display_name_len CHECK (display_name IS NULL OR length(display_name) BETWEEN 1 AND 64)`)
   - `status VARCHAR(16) NOT NULL DEFAULT 'active'` (`CONSTRAINT ck_users_status CHECK (status IN ('active', 'disabled'))`)
   - `created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()`
   - `updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()`
   - Index: `CREATE UNIQUE INDEX IF NOT EXISTS uq_users_email_lower ON public.users (lower(email));`

2. **`public.refresh_tokens`**:
   - `token_hash CHAR(64) PRIMARY KEY` (`CONSTRAINT ck_refresh_tokens_hash_hex CHECK (token_hash ~ '^[0-9a-f]{64}$')`)
   - `user_id TEXT NOT NULL REFERENCES public.users(user_id) ON DELETE CASCADE`
   - `family_id UUID NOT NULL`
   - `device_info TEXT NULL` (`CONSTRAINT ck_refresh_tokens_device_info_len CHECK (device_info IS NULL OR length(device_info) <= 256)`)
   - `auth_time TIMESTAMPTZ NOT NULL DEFAULT NOW()`
   - `expires_at TIMESTAMPTZ NOT NULL` (`CONSTRAINT ck_refresh_tokens_time_order CHECK (expires_at > created_at)`)
   - `revoked_at TIMESTAMPTZ NULL`
   - `replaced_by_hash CHAR(64) NULL` (`CONSTRAINT ck_refresh_tokens_replaced_hash CHECK (replaced_by_hash IS NULL OR replaced_by_hash ~ '^[0-9a-f]{64}$')`)
   - `created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()`
   - Table constraint: `CONSTRAINT ck_refresh_tokens_replaced_implies_revoked CHECK (replaced_by_hash IS NULL OR revoked_at IS NOT NULL)`
   - Indexes:
     - `idx_refresh_tokens_user_id ON public.refresh_tokens (user_id)`
     - `idx_refresh_tokens_family_id ON public.refresh_tokens (family_id)`
     - `idx_refresh_tokens_expires_at ON public.refresh_tokens (expires_at) WHERE revoked_at IS NULL`

### 2.2 Fail-Closed Migration Preconditions, Rollback Safety & Namespace Disjointness
1. **Exact `0007` Baseline Verification (`0008/forward.sql`)**: Before creating tables, abort fail-closed unless `public.user_training_sets` matches `0007`:
   - Columns/types/nullability/default: `user_id TEXT NOT NULL`, `training_set_id INTEGER NOT NULL`, `status VARCHAR(16) NOT NULL`, `lease_id UUID NOT NULL`, `leased_at TIMESTAMPTZ NOT NULL`, `lease_expires_at TIMESTAMPTZ NOT NULL`, `completed_at TIMESTAMPTZ NULL`, `updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()`.
   - Constraints: `user_training_sets_pkey`, `user_training_sets_training_set_id_fkey`, `ck_user_training_sets_user_id`, `ck_user_training_sets_status`, `ck_user_training_sets_time_order`, `ck_user_training_sets_state_invariant`.
   - Indexes: `idx_user_training_sets_lease_expire`, `idx_user_training_sets_user_status`, `idx_user_training_sets_training_set_id`.
2. **Namespace Collision Guard**:
   - `0008/forward.sql` aborts fail-closed if `EXISTS (SELECT 1 FROM public.user_training_sets WHERE user_id ~ '^usr_[0-9a-f]{32}$')`.
   - `AppSettings` (`validate_tenant_id`) aborts fail-closed if `DEFAULT_TENANT_ID` matches `\Ausr_[0-9a-f]{32}\Z`.
   - Issuer-side cutover precondition: no external `P0-2` token issuer may issue `sub` matching `\Ausr_[0-9a-f]{32}\Z`; any affected principal must be migrated before `0008` cutover.
3. **Target Cleanliness (`0008/forward.sql`)**: Abort fail-closed if `public.users` or `public.refresh_tokens` already exists (`CREATE TABLE`, never `IF NOT EXISTS`).
4. **Fail-Closed Rollback Guard (`0008/rollback.sql`)**:
   - Acquire locks in global `users`-first order:
     1. `LOCK TABLE public.users IN ACCESS EXCLUSIVE MODE;`
     2. `LOCK TABLE public.refresh_tokens IN ACCESS EXCLUSIVE MODE;`
     3. `LOCK TABLE public.user_training_sets IN SHARE ROW EXCLUSIVE MODE;`
   - Inspect populated auth/managed-lease state: count rows in `public.users`, `public.refresh_tokens`, and `public.user_training_sets WHERE user_id ~ '^usr_[0-9a-f]{32}$'`.
   - If ANY count `> 0` AND `COALESCE(current_setting('kline.rollback_confirm', true), '') <> 'ALLOW_DROP_POPULATED_AUTH_CORE'`: abort fail-closed (`RAISE EXCEPTION`) so rollback never silently destroys accounts or leaves orphaned managed leases blocking a future `0008/forward.sql`.
   - If explicitly confirmed via `kline.rollback_confirm = 'ALLOW_DROP_POPULATED_AUTH_CORE'`: delete managed `^usr_[0-9a-f]{32}$` rows from `public.user_training_sets` in the same transaction before dropping `public.refresh_tokens` and `public.users` (without `IF EXISTS`, matching repo convention).
   - **Quiesced cutover & downgrade contract**: `0008/rollback.sql` is an emergency quiesced-window operation (stop all API traffic before rolling back). Rolling back application code without `0008` tables causes `0007` (`P0-2`) code to lack `public.users` liveness enforcement for un-expired `usr_*` Access Tokens; waiting out configured TTLs is unsafe whenever any token was minted with a longer TTL, the downgraded verifier permits greater leeway/clock skew, or an in-flight request minted after quiescence began. Therefore, reopening traffic after `0008/rollback.sql` + code downgrade **REQUIRES** either rotating `AUTH_JWT_SECRET` (immediately invalidating all previously minted managed `usr_*` tokens) or deploying a targeted `P0-2` hotfix rejecting `\Ausr_[0-9a-f]{32}\Z`, while live production rollback remains governed by `WP-B5` quiesced runbooks.
5. **Startup & `/readyz` Schema Readiness**:
   - `main.py` lifespan and `routes.py` `/readyz` require non-null `to_regclass(...)` for all three tables: `public.user_training_sets`, `public.users`, and `public.refresh_tokens`.
6. **Pilot Role & Reset Compatibility**:
   - `backend/sql/pilot_init.sh` grants `SELECT, INSERT, UPDATE, DELETE` on `public.users` and `public.refresh_tokens` to `kline_pilot_app`.
   - `backend/qmt_pilot_db.py` sets `CONTRACT_VERSION = "1.21"`, updates `PILOT_REQUIRED_TABLES`, `PILOT_RESET_TABLES` (with `public.refresh_tokens` and `public.users`), `_BUSINESS_CATALOG_FINGERPRINT_SQL` (7 business tables), and regenerated `CANONICAL_BUSINESS_CATALOG_SHA256`.

---

## 3. Auth Architecture, Concurrency Invariants & API Contract

### 3.1 Global Lock Ordering & Deadlock Prevention
All PostgreSQL transactions touching managed users enforce one strict total lock hierarchy:
1. **`public.users` row lock FIRST**:
   - Destructive account deletion (`DELETE /auth/account`): `SELECT status FROM public.users WHERE user_id = $1 FOR UPDATE` — if no row exists OR `status != 'active'`, exit immediately before acquiring the `uts:` advisory lock or deleting `public.user_training_sets` rows, and return `401 unauthorized`.
   - Managed-user lease & auth writers/readers (`AsyncpgLeaseRepository.reserve_meta`, `confirm`, `authorize_download`; `AsyncpgAuthRepository.create_refresh_token`, `rotate_refresh_token`, `revoke_refresh_family_by_token_hash`): acquire `SELECT 1 FROM public.users WHERE user_id = $1 AND status = 'active' FOR KEY SHARE` (or `SELECT status FROM public.users WHERE user_id = $1 FOR KEY SHARE` in `rotate_refresh_token`/`revoke`) **before** any advisory lock or child table access.
2. **Per-key advisory xact lock SECOND**:
   - Leases & account delete: `SELECT pg_advisory_xact_lock(hashtextextended('uts:' || $1::text, 0))` (explicit 2-arg `hashtextextended(text, bigint)`).
   - Refresh rotation & logout: `SELECT pg_advisory_xact_lock(hashtextextended('rtfam:' || $1::text, 0))` (keyed by `family_id::text`).
   - Pre-tx owner/family discovery for `rotate_refresh_token` and `revoke_refresh_family_by_token_hash`: execute an **autocommit / pre-transaction** read-only lookup `SELECT user_id, family_id FROM public.refresh_tokens WHERE token_hash = $1` **before** opening the write transaction (`conn.transaction()`), so no relation lock on `refresh_tokens` is ever held across the wait for `public.users`. Inside the write transaction, re-read target row with `FOR UPDATE` after `users` (`FOR KEY SHARE`) and `rtfam:` advisory lock, and verify `row.user_id` & `row.family_id` match.
3. **Child table row locks/mutations THIRD**:
   - `public.refresh_tokens` (`FOR UPDATE`) and/or `public.user_training_sets`.
4. **Lease Reclaim Coordination (`AsyncpgLeaseRepository.rollback_expired`)**:
   - `rollback_expired` deletes across arbitrary tenants without locking `public.users`. To prevent multi-row `40P01` deadlocks against `DELETE /auth/account`'s `DELETE FROM public.user_training_sets WHERE user_id = $1`, `rollback_expired` selects expired rows with `FOR UPDATE SKIP LOCKED` sorted deterministically (`ORDER BY user_id, training_set_id`) before deleting them. Rows actively locked by a deleting account are safely skipped and deleted by `DELETE /auth/account`.

### 3.2 Bounded `scrypt` Admission Pool (`backend/app/scrypt_pool.py`)
- Uses stdlib `hashlib.scrypt` (`N=16384`, `r=8`, `p=1`, `dklen=32`, 16-byte `secrets.token_bytes`, `maxmem=64*1024*1024`) + `hmac.compare_digest`. Hash string format: `scrypt$n=16384$r=8$p=1$<salt_b64>$<dk_b64>`.
- Custom fixed-worker daemon `threading.Thread` pool (`AUTH_SCRYPT_MAX_WORKERS`, default `2`, `1..8`) + bounded `collections.deque` wait queue synchronized via `threading.Condition`, enforcing `active_workers + len(queue) <= AUTH_SCRYPT_MAX_INFLIGHT` (default `8`, `1..64`).
- Admission failure (`active_workers + len(queue) >= AUTH_SCRYPT_MAX_INFLIGHT`) or post-shutdown submission raises `ScryptPoolSaturatedError` → HTTP `503 {"error": "service_unavailable"}` + `Retry-After: 1`.
- **Queued & Running Cancellation Safety**:
  - Slot is acquired atomically under `threading.Condition` when enqueuing work item (`collections.deque`), before notifying a worker thread.
  - **Queued cancellation**: If the awaiting coroutine is cancelled (`asyncio.CancelledError`) before a worker pops the item from the deque, the caller synchronously acquires the `Condition`, removes the item directly from the deque, decrements in-flight reservation immediately, and zeroes/clears secret references (`password`, `salt` / task payload) so queued capacity frees instantaneously and no worker ever executes cancelled queued work.
  - **Running cancellation**: Once a worker pops an item from the deque, `active_workers` holds the slot until `hashlib.scrypt` finishes on that thread (even if the awaiting coroutine is cancelled), decrementing `active_workers` and clearing secret references in the worker's `finally:` block — zero slot leaks and zero worker oversubscription.
  - `main.py` lifespan `finally:` calls `scrypt_pool.shutdown()`, rejecting/draining queued items cleanly and joining active workers.
- **Lock Isolation**: Password hashing/verification runs strictly outside DB locks/transactions. Unknown-email logins still run a dummy `verify` to mitigate user-enumeration timing side channels.

### 3.3 Access Token & Refresh Token Rotation / Reuse Detection
- **Access Token (HS256 via `app/auth.py`)**:
  - Claims: `sub` (`usr_<32hex>`), `iat`, `exp` (`AUTH_ACCESS_TOKEN_TTL_SECONDS`, default `900`, `60..3600`), `token_use="access"`, `auth_time` (int Unix timestamp of original authentication, preserved across rotations), plus optional `iss`/`aud`.
  - Refresh Tokens: `secrets.token_urlsafe(32)`, stored strictly as SHA-256 hex (`token_hash`). Each login/register starts a new `family_id = uuid4()` with **fixed absolute family expiry** `now + AUTH_REFRESH_TOKEN_TTL_SECONDS` (default `2592000` = 30d, `300..7776000`). Rotations preserve `family_id`, `auth_time`, and `expires_at` (never extended).
- **`POST /auth/refresh` Reuse-First Commit Rule**:
  1. Pre-tx read-only lookup (`SELECT user_id, family_id FROM public.refresh_tokens WHERE token_hash = $1`); if missing → `401 unauthorized`.
  2. Write tx: lock `public.users` (`FOR KEY SHARE`) → lock `pg_advisory_xact_lock('rtfam:' || family_id)` → lock target `public.refresh_tokens` row (`FOR UPDATE`).
  3. **Check reuse FIRST (before checking `expires_at` or user status)**: if `replaced_by_hash IS NOT NULL` or `revoked_at IS NOT NULL`:
     - Execute `UPDATE public.refresh_tokens SET revoked_at = COALESCE(revoked_at, $2) WHERE family_id = $1 AND revoked_at IS NULL`.
     - Return `RefreshOutcome.REUSE_DETECTED` and **COMMIT** the transaction normally (never raise inside `async with conn.transaction():`). Route then returns `401 {"error": "unauthorized"}` + `WWW-Authenticate: Bearer`.
  4. Check user `status == 'active'` (if not active → `401`).
  5. Check `expires_at > now` (if expired → `401`).
  6. Insert new `refresh_tokens` row (same `family_id`, `auth_time`, `expires_at`) and update old row `SET revoked_at = $now, replaced_by_hash = $new_hash`. Commit and mint fresh Access Token.
- **`POST /auth/logout`**: Same pre-tx discovery + write tx lock order (`users FOR KEY SHARE` → `rtfam:` advisory lock → `UPDATE public.refresh_tokens SET revoked_at = COALESCE(revoked_at, $now) WHERE family_id = $fam AND revoked_at IS NULL`) → `204 No Content` (idempotent; unknown/already-revoked token also returns `204`).

### 3.4 Endpoints, Wire Contracts & Compatibility
All JSON auth responses set `Cache-Control: no-store` and `Pragma: no-cache`. Every error response uses `ErrorResponse` (`{"error": "<code>"}`, enum: `lease_expired`, `not_found`, `unauthorized`, `validation_error`, `rate_limited`, `method_not_allowed`, `internal_error`, `email_already_registered`, `invalid_credentials`, `reauth_required`, `payload_too_large`, `service_unavailable`).

**Input Normalization & Bounds**:
- `email`: `strip().lower()`, ASCII length `3..254`, matches `^[A-Za-z0-9.!#$%&'*+/=?^_`{|}~-]+@(?:[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z]{2,63}$`, no control chars.
- `password`: on register, length `8..128` Unicode chars, UTF-8 `<= 256` bytes, non-whitespace-only (`bool(password.strip())`); on login, length `1..128` chars, UTF-8 `<= 256` bytes, non-whitespace-only. No silent password trimming.
- `display_name`: optional nullable string; trimmed, empty becomes `None`, max `64` chars (`<= 256` UTF-8 bytes), no control chars.
- `device_info`: optional nullable string; trimmed, empty becomes `None`, max `256` chars (`<= 512` UTF-8 bytes), no control chars.
- `refresh_token`: required string, non-empty `1..512` chars, no whitespace/control chars.
- All request DTOs forbid unknown fields (`extra="forbid"` → `422`).

**Request & Response Wire Schemas (OpenAPI 3.0.3 `1.6`)**:
- `RegisterRequest`: required `[email, password]`, optional `[display_name, device_info]`.
- `LoginRequest`: required `[email, password]`, optional `[device_info]`.
- `RefreshRequest`: required `[refresh_token]`, optional `[device_info]`.
- `LogoutRequest`: required `[refresh_token]`, no optional fields.
- `UserProfile`: required `[user_id, email, display_name, status, created_at]` (`user_id`: `^usr_[0-9a-f]{32}$`, `email`: `email`, `display_name`: `string | null`, `status`: `"active" | "disabled"`, `created_at`: `date-time`). Never exposes `password_hash`.
- `TokenPair`: required `[access_token, refresh_token, token_type, expires_in]` (`token_type`: `"bearer"`, `expires_in`: `int >= 1`).
- `AuthSessionResponse`: required `[user (UserProfile), tokens (TokenPair)]`.
- `UserMeResponse`: required `[user (UserProfile)]`.

**Routes** (every `/auth/*` path enforces the 64 KiB pre-routing cap → `413 payload_too_large`):
- `POST /auth/register` (`RegisterRequest`) → **atomic single-transaction** insert of `public.users` + initial `public.refresh_tokens` (`create_user_with_refresh_token`) → `201 AuthSessionResponse` (`409 email_already_registered`, `413`, `422`, `429`, `503`).
- `POST /auth/login` (`LoginRequest`) → `200 AuthSessionResponse` (`401 invalid_credentials` uniformly for wrong email/wrong password/disabled user, `413`, `422`, `429`, `503`).
- `POST /auth/refresh` (`RefreshRequest`) → `200 AuthSessionResponse` (`401 unauthorized` + `WWW-Authenticate: Bearer`, `413`, `422`, `429`, `503`).
- `POST /auth/logout` (`LogoutRequest`) → `204 No Content` (`413`, `422`, `429`, `503`).
- `GET /auth/me` (Managed Bearer) → `200 UserMeResponse` (`401 unauthorized`, `413`, `429`, `503`). Never falls back to `legacy_compat`.
- `DELETE /auth/account` (Managed Bearer + **bodyless** OpenAPI 3.0.3 required header parameter `X-Confirm-Account-Deletion: DELETE`) → `204 No Content` (`401 unauthorized`, `403 reauth_required`, `413`, `422`, `429`, `503`).
  - **100% OpenAPI 3.0.3 portable**: NO `requestBody` on `DELETE`; all reverse proxies, caches, and HTTP clients reliably preserve headers without stripping/rejecting `DELETE` bodies.
  - **Execution flow & fresh re-authentication**:
    1. Require valid managed Bearer Access Token (`token_use == "access"`, finite non-bool int `auth_time`, rejecting future `auth_time > now + AUTH_JWT_LEEWAY_SECONDS` as `401 unauthorized`) and active `public.users` row (`401 unauthorized` if deleted/disabled, `503` DB error).
    2. Parse optional header `X-Confirm-Account-Deletion` (no `422` before Bearer auth) and require exact value `"DELETE"` (`422 {"error": "validation_error"}` if missing or unequal).
    3. Enforce fresh login age `now - auth_time <= AUTH_DELETE_REAUTH_MAX_AGE_SECONDS` (default `300`, range `30..900`; `403 {"error": "reauth_required"}` when stale — note `POST /auth/refresh` preserves the original `auth_time`, so stale sessions must re-login via `POST /auth/login`).
    4. Execute single atomic transaction (`users`-first lock order): `SELECT status FROM public.users WHERE user_id = $1 FOR UPDATE` — if missing (e.g., lost concurrent `DELETE /auth/account` race) or `status != 'active'` (intervening disable), roll back cleanly BEFORE acquiring `uts:` or touching `public.user_training_sets` and return `401 {"error": "unauthorized"}` + `WWW-Authenticate: Bearer`. Otherwise acquire `pg_advisory_xact_lock(hashtextextended('uts:' || $1::text, 0))` → `DELETE FROM public.user_training_sets WHERE user_id = $1` → `DELETE FROM public.users WHERE user_id = $1` (assert exact row count == 1; cascades `refresh_tokens`; never touches `public.training_sets` or other tenants).
  - **Authorization-time semantics**: Newly incoming Bearer API requests fail immediately with `401` once commit completes; already-minted S3 presigned URLs and already-authorized in-flight download streams retain their remaining short TTL / transfer lifetime.

**Compatibility Rules**:
- **Classifier boundary**: Managed identity is defined strictly by exact full-match regex `MANAGED_USER_ID_RE = re.compile(r"\Ausr_[0-9a-f]{32}\Z")` (not `usr_` prefix).
- **Non-managed `sub` on `/training-sets/*`**: Preserves 100% verbatim `P0-2` behavior — does NOT inspect/reject `token_use`, does NOT require `auth_time`, and does NOT query `public.users`.
- **Managed `sub` (`usr_<32hex>`)**: Strictly requires `token_use == "access"`, positive finite non-bool int `auth_time` (with future timestamp check `auth_time <= now + AUTH_JWT_LEEWAY_SECONDS`), AND active row in `public.users` (`status == 'active'`). Deleted/disabled accounts immediately fail `401` on `/auth/*` and `/training-sets/*` (`meta`, `download`, `confirm`, and legacy `GET /training-sets/meta` when Bearer token is supplied); DB failure returns `503 service_unavailable`.
- **`legacy_compat`**: Unauthenticated requests with missing `Authorization` header under `AUTH_MODE=legacy_compat` still fall back to `DEFAULT_TENANT_ID`; `ALLOW_LEGACY_GET_META=true` preserves `200 + Deprecation: true` (or `405` when disabled). `/auth/me` and `/auth/account` NEVER fall back to `legacy_compat`.
- **`AUTH_JWT_SECRET` Unset** (valid under `legacy_compat`): `/auth/register`, `/auth/login`, `/auth/refresh` fail-closed with `503 {"error": "service_unavailable"}` before `scrypt` work or DB writes.

### 3.5 Bounded Rate Limiting, 64 KiB Body Cap & Real HTTP Error Precedence
- Extend `BoundedSlidingWindowRateLimiter` (`backend/app/rate_limit.py`) with two separate bounded sliding-window maps (sharing `max_buckets`, `window_seconds`, overflow pattern, and trusted-proxy `resolve_client_ip`):
  - Auth per-IP limit (`AUTH_RATE_LIMIT_IP_MAX_REQUESTS`, default `20`).
  - Auth per-`(client_ip, normalized_email)` limit (`AUTH_RATE_LIMIT_EMAIL_MAX_REQUESTS`, default `10`) for `POST /auth/register` and `POST /auth/login`.
- Pure ASGI `AuthBodyLimitMiddleware` runs **inside** global IP `rate_limit_middleware` and **before** Starlette routing, inspecting every `/auth` or `/auth/*` request **once admitted into ASGI by Uvicorn**:
  1. If `Content-Length` is present: reject synthetic malformed/negative/conflicting ASGI `Content-Length` values with `422 {"error": "validation_error"}` and values `> 65536` with immediate `413 {"error": "payload_too_large"}` without reading body. (Note: on live TCP HTTP/1.1 connections, framing-invalid `Content-Length` headers such as non-integers, negative lengths, or duplicate conflicting `Content-Length` headers are rejected at the HTTP/1.1 parser boundary by Uvicorn/h11 before ASGI sees the request.)
  2. Read request body eagerly up to `65536 + 1` bytes before routing; abort immediately with `413 {"error": "payload_too_large"}` if cumulative bytes `> 65536`; otherwise replay the buffered `<= 65536` bytes through `receive` (preserving subsequent `http.disconnect` forwarding).
  - Guarantees both valid `Content-Length > 64 KiB` and chunked `> 64 KiB` requests on ANY `/auth/*` path (including `GET /auth/me`, `DELETE /auth/account`, or unmatched `/auth/unknown`) deterministically return `413` before `404`/`405`/`422`. Non-`/auth/*` paths pass through untouched.
- **Exact Actual HTTP Error Precedence (for requests admitted into ASGI)**:
  1. Probe exemptions (`/health`, `/healthz`, `/readyz`).
  2. Global IP rate limit (`429 rate_limited`).
  3. `/auth/*` pre-routing 64 KiB body cap (`413 payload_too_large`).
  4. Starlette path/method routing (`404` / `405 method_not_allowed`).
  5. FastAPI JSON decode of body (`422 validation_error` on malformed JSON).
  6. Route dependencies: Bearer header/JWT decode (`401`) → per-user rate limit (`429`) → managed-user DB liveness (`401` / `503`).
  7. Pydantic body / Query validation (`422 validation_error`).
  8. Auth handler pipeline: for `POST /auth/{register,login,refresh,logout}` → auth-IP & `(IP, email)` rate limits (`429`) → `AUTH_JWT_SECRET` check (`503`) → bounded `scrypt` pool (`503 Retry-After: 1`) → DB transaction & domain result (`409` / `401` / `503` / `2xx`); for `DELETE /auth/account` (after step 6 Bearer + user rate limit + DB liveness) → `X-Confirm-Account-Deletion: DELETE` header check (`422 validation_error`) → `auth_time` freshness check (`403 reauth_required`) → atomic `users FOR UPDATE` recheck + deletion (`401` if concurrent delete/disable / `503` / `204`).

---

## 4. DDL Snapshot Chain, M0.1 Solution B, Local Compose & CI Sync

### 4.1 Snapshot Chain & `0007` Historical Pinning
- Update HEAD 7-table artifacts: `backend/sql/schema.sql`, `backend/sql/pilot_init.sh`, `backend/qmt_pilot_db.py`, `backend/publish_manifest.py` (docstring if applicable), `backend/tests/fixtures/business_catalog_fingerprint.txt`, `docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql` (exact 7-table counts & `schema.sql md5`).
- Pin `backend/sql/migrations/0007_multi_tenant_user_training_sets/rehearse.sh` **cohesively** to `POST_0007_SHA="9c6069c9"` for ALL `0007` comparison inputs: `schema.sql`, `p6b-schema-shape-check.sql`, `business_catalog_fingerprint.txt`, `_BUSINESS_CATALOG_FINGERPRINT_SQL`, and `CANONICAL_BUSINESS_CATALOG_SHA256` (both normal scenarios AND `--generate-snapshot` mode), while still exercising `P10`/`P15` cleanly and leaving `0007/README.md` untouched. Keep `9c6069c9` as the explicit pre-`WP-B5` Cloud/NAS release checkout ref (checked before Cloud builds or NAS syncs) without editing frozen `WP-B5` deployment files.
- Update `.github/workflows/schema-smoke.yml`:
  - `fetch-depth: 0` on git-history jobs.
  - Lines 75–83 fresh deploy checks: update to HEAD 7-table P6b pass banner and 7 application tables.
  - Historical `0007` rehearsal job (lines 333 & 370): pin both post-0007 P6b comparisons to `git show 9c6069c9:docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql`.
  - `postgres-runtime-smoke` runs `0008_auth_core` forward → populated-rollback-reject → confirmed-rollback → `9c6069c9` P6b → second-forward → HEAD P6b directly against the job's `postgres:15` service (mirroring the `0007` rehearsal step).
  - A dedicated `auth-core-pg-integration` job runs `backend/tests/auth_core_pg_integration.py` (0-skip JUnit XML check) against `postgres:15.12` (leaving `pilot-pg-integration` and `publish-compose-e2e` untouched for `test_qmt_pilot_db.py`), with `backend/tests/auth_core_pg_integration.py` added to `on.pull_request.paths`.

### 4.2 M0.1 Solution B (`"1.20" -> "1.21"`)
- Governance docs & backend tests: `docs/governance/m01-schema-versioning-contract.md`, `kline_trainer_modules_v1.4.md`, `test_frozen_contract_texts.py`, `test_publish_bundle.py`, `test_qmt_pilot_db.py`, `test_schema.py`, `test_openapi.py`, `test_env_example_coverage.py`, `test_migrations.py`, `test_compose_deployment.py`.
- Allowlisted iOS files (**strictly ONLY these 7 files**, version string `"1.20" -> "1.21"` and `0008_auth_core` in `M01MatrixSyncGuardTests.swift`):
  1. `ios/Contracts/Sources/KlineTrainerContracts/Models/Models.swift`
  2. `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/CycleFibTimeRulerIntegrationTests.swift`
  3. `ios/Contracts/Tests/KlineTrainerContractsTests/ModelsTests.swift`
  4. `ios/Contracts/Tests/KlineTrainerContractsTests/Render/RenderStateBuilderTests.swift`
  5. `ios/Contracts/Tests/KlineTrainerPersistenceTests/GoldenWavePersistenceRoundtripTests.swift`
  6. `ios/Contracts/Tests/KlineTrainerPersistenceTests/M01MatrixSyncGuardTests.swift`
  7. `ios/Contracts/Tests/KlineTrainerPersistenceTests/PolylinePersistenceRoundtripTests.swift`

### 4.3 Local Compose & `.env.example`
- `backend/docker-compose.yml`: remove `env_file: [.env]` from `db` service (pass explicit `POSTGRES_USER`, `POSTGRES_PASSWORD`, `POSTGRES_DB`); forward `AUTH_JWT_*`, `AUTH_ACCESS_TOKEN_TTL_SECONDS`, `AUTH_REFRESH_TOKEN_TTL_SECONDS`, `AUTH_DELETE_REAUTH_MAX_AGE_SECONDS` (`${AUTH_DELETE_REAUTH_MAX_AGE_SECONDS:-300}`), `AUTH_SCRYPT_*`, and `AUTH_RATE_LIMIT_*` explicitly to `api` with safe defaults (`${VAR:-...}`) so `legacy_compat` defaults remain backward-compatible while local `.env` settings (`AUTH_JWT_SECRET`, non-default `AUTH_DELETE_REAUTH_MAX_AGE_SECONDS`, etc.) flow cleanly into `api`. Leave `backend/docker-compose.prod.yml` untouched.
- `backend/.env.example` & `test_env_example_coverage.py`: document and cover every new `AUTH_*` key symmetrically.

---

## 5. Verification Matrix
1. **Unit tests (no PG, 0-skip, `backend/tests/test_*.py`)**:
   - `cd backend && python -m pytest tests/ -q -rs`: OpenAPI `1.6` (including bodyless `DELETE /auth/account` header validation, `403 reauth_required`, and `413`/`503`s), schema 7-table AST, env coverage, Compose env forwarding (`AUTH_DELETE_REAUTH_MAX_AGE_SECONDS` non-default override), frozen contract `"1.21"`, scrypt pool saturation + queued deque removal/secret wipe on cancel + running cancellation capacity recovery, auth core flows (including future `auth_time` rejection, concurrent double-delete & intervening disable → `401` before touching `user_training_sets`, and `P0-2` secret-rotation invalidation of minted `usr_*` tokens on downgrade), error precedence (`429 > 413` on both `Content-Length` and chunked routes including non-body/unmatched `/auth/*` routes, plus real local TCP `uvicorn` HTTP/1.1 test for `Content-Length > 64 KiB` and chunked `> 64 KiB` returning clean `413`), `legacy_compat` non-regression, non-managed `sub` with arbitrary `token_use` preserved, atomic register rollback on session write failure.
2. **Migration rehearsals (Docker PG 15.12)**:
   - `./backend/sql/migrations/0007_multi_tenant_user_training_sets/rehearse.sh` (cohesive `506f9c80 -> 9c6069c9` historical truth).
   - `./backend/sql/migrations/0008_auth_core/rehearse.sh` (`forward -> rollback -> forward` + HEAD P6b + 7-table catalog fingerprint alignment + populated rollback fail-closed rejection + confirmed rollback cleanup & re-forward).
3. **Live PG concurrency integration (`backend/tests/auth_core_pg_integration.py`, non-`test_*.py` filename)**:
   - Register/login/reserve/download/confirm; concurrent refresh rotation vs replay vs logout committed family revocation (`401`); full-slot `503 Retry-After: 1` & cancel recovery; atomic `DELETE /auth/account` cross-tenant isolation, concurrent double-delete (`204` + `401`, zero `500`), intervening account disable before `FOR UPDATE` (`401`, zero `user_training_sets` deleted), & concurrent `DELETE` vs `reserve_meta`/`confirm`/`rollback_expired` with zero `40P01` deadlocks; immediate `401` on old Access Tokens after delete; `legacy_compat` non-regression.
4. **Local Compose Auth Smoke Recipe**:
   - Start `db` with `backend/docker-compose.yml` → explicitly provision `backend/sql/schema.sql` (`psql -v ON_ERROR_STOP=1 -f backend/sql/schema.sql`) → pass explicit 32+ byte `AUTH_JWT_SECRET` and a non-default `AUTH_DELETE_REAUTH_MAX_AGE_SECONDS` (e.g. `45`) in local compose `.env` → start `api` → verify `/readyz` == `200` and non-default `AUTH_DELETE_REAUTH_MAX_AGE_SECONDS` is active inside `api`, register, login, reserve via Bearer Token, refresh + replay revocation `401`, `DELETE /auth/account` with `X-Confirm-Account-Deletion: DELETE`, immediate `401` on old token → `docker compose down -v`.
5. **Engineering quality & diff audit**:
   - `scripts/quality-check.sh --incremental --python --shell --base origin/main --head HEAD --enforce-mode observe` and strict `git diff --name-only origin/main` boundary check.
