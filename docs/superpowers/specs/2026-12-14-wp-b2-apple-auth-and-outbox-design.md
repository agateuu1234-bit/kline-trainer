# WP-B2 Design Specification: Sign in with Apple (RS256), Single-Use Challenges, Account Linking & Encrypted Persistent Revocation Outbox (`0009_apple_auth_and_outbox`)

- **Status**: Approved (Draft v5 — L3 Spec Review `PASS` in Round 5)
- **Work Package**: `WP-B2` (Track 2)
- **Branch**: `feat/wp-b2-apple-auth-and-outbox` (off `origin/main` @ `4ca6040a`, which includes PR #288 `WP-B1` @ `a145a51e`)
- **Contract Version**: M0.1 Solution B `"1.21" -> "1.22"`, OpenAPI `3.0.3` `info.version = "1.7"`, FastAPI `app.version = "1.7"`
- **Migration**: `backend/sql/migrations/0009_apple_auth_and_outbox/` (strictly 3 new tables, 1 new owned sequence `public.user_identities_id_seq`, and nullable relaxation on `public.users`)
- **Runtime Dependency**: Sole new runtime dependency `cryptography==51.0.1` (`backend/requirements-api.txt` grows from 6 to 7 controlled packages; also pinned identically in `backend/requirements.txt` and `backend/requirements-test.txt`; zero `httpx` in production; `pandas-ta` remains forbidden)

---

## 1. Scope & Explicit Non-Goals

### 1.1 In Scope
1. **Migration `0009_apple_auth_and_outbox` + Snapshot Chain**:
   - Relax `public.users.email` and `public.users.password_hash` to `NULL` (with paired check and partial unique index `uq_users_email_lower ... WHERE email IS NOT NULL`) for passwordless Sign in with Apple accounts.
   - Add strictly 3 tables: `public.user_identities`, `public.apple_auth_challenges`, `public.apple_revocation_outbox` (plus `IMMUTABLE` SQL credential validator `public.is_valid_apple_revocation_credentials(jsonb)`).
   - Sync `backend/sql/schema.sql`, `backend/sql/pilot_init.sh`, `backend/qmt_pilot_db.py` (`CONTRACT_VERSION = "1.22"` + 10-table/3-sequence catalog fingerprint), `backend/publish_manifest.py`, `backend/tests/fixtures/business_catalog_fingerprint.txt`, `docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql`, `0008/rehearse.sh` (pinned to `a145a51e`), `.github/workflows/schema-smoke.yml`, and M0.1 Solution B (`"1.21" -> "1.22"` across docs, backend guards, and strictly 7 allowlisted iOS files).
2. **Envelope Encryption & Apple Transport (`backend/app/apple_auth.py`)**:
   - Independent rotatable keyring (`APPLE_TOKEN_ENCRYPTION_KEYS` + `APPLE_TOKEN_ENCRYPTION_ACTIVE_KEY_ID`) using per-message HKDF-SHA256 + AES-256-GCM bound to `(kid, user_id, apple_client_id)` AAD. Never uses `AUTH_JWT_SECRET`.
   - Single-origin pinning + HTTPS-before-redirect HTTP client using Python stdlib `asyncio.open_connection(..., ssl=...)` under a single `asyncio.timeout(APPLE_HTTP_TIMEOUT_SECONDS)` covering DNS, TLS, redirects, headers, and chunked/sized body reads (zero non-daemon thread pools blocking process exit), unified across `APPLE_JWKS_URL`, `APPLE_TOKEN_URL`, and `APPLE_REVOKE_URL` in all modes (`strict` and `legacy_compat`). Zero static JWKS env var injection.
3. **Sign in with Apple Endpoints & OpenAPI `1.7`**:
   - `POST /auth/apple/challenge` (`login` / `link` single-use SHA-256-hashed `nonce` challenges).
   - `POST /auth/apple` (RS256 JWKS verification, atomic challenge consumption, `client_id = verified_aud` ES256 code exchange with strict scalar-`aud` & `sub`-binding verification on returned `id_token`, `users`-first lock/write ordering, per-audience revocation credential retention, exchange-vs-deletion outbox handoff, Hide My Email repeat-login retrieval without duplicate accounts, zero unverified-email auto-merge).
   - `POST /auth/apple/link` (authenticated email+password user linking Apple identity with mandatory current password `scrypt` check + `link` challenge, deterministic caller-identity read under `users` lock, `409` on cross-user or conflicting subject races, and exchange-vs-deletion outbox handoff).
4. **App Store 5.1.1(v) Revocation Outbox & Supervised Worker (`backend/app/apple_outbox.py`, `scheduler_main.py`)**:
   - Extend `DELETE /auth/account` (`users`-first lock order, asserting exact `1` deleted `users` row before outbox enqueue for every stored audience credential) with unified claim + `lease_token` fencing protocol (`204` bodyless on non-Apple or all-succeeded revocation; `202` `AccountDeletionPendingResponse` on `pending_retry`; `200` `AccountDeletionDeadLetterResponse` on `dead_letter` — never noop).
   - Supervised background outbox drain + challenge cleanup task in `scheduler_main.py` whose `finally` guarantees task cancellation, advisory unlock, and `pool.close()` are never bypassed.

### 1.2 Explicit Non-Goals (Hard Boundaries)
- **No `WP-B3` / `WP-B4`**: **NO** `sync_*` tables, `sync_settled_seq`, `sync_state_seq`, or `/sync/*` endpoints.
- **No `WP-B5` / Production / NAS**: **NEVER** modify `backend/docker-compose.prod.yml`, `backend/DEPLOY_CLOUD.md`, `docs/runbooks/2026-08-24-qmt-nas-deployment.md`, or production/NAS test sections.
- **Zero New Cash Spend & Zero Live Apple Calls**: Local Docker PG 15.12 + local self-signed TLS HTTPS server verification only.
- **Zero Track 1 (`WP-A2`) Conflict**: **NEVER** modify iOS UI, rendering, theme, `.github/scripts/catalyst-*-baseline.txt`, or `project.pbxproj`; edit **ONLY** the 7 fixed M0.1 Solution B iOS files (§5.2).

---

## 2. Database Contract (`0009_apple_auth_and_outbox`)

All DDL explicitly schema-qualifies `public.` and runs under `SET LOCAL search_path = public, pg_temp;`. `0009/forward.sql` MUST NOT use `IF NOT EXISTS`; `0009/rollback.sql` MUST NOT use `IF EXISTS` on `DROP TABLE`. Total application business tables increase from `7` to `10`; owned sequences increase from `2` to `3` (sole new sequence: `public.user_identities_id_seq`).

> **PostgreSQL 15 regex bound rule**: PostgreSQL 15 rejects `{min,max}` repetition bounds exceeding `255`. All ciphertext format checks therefore combine `IS NOT NULL`, the regex `^v1:[A-Za-z0-9._-]{1,64}:[A-Za-z0-9_-]{16}:[A-Za-z0-9_-]+$`, and `char_length(...) BETWEEN 44 AND 8192`.

### 2.1 Precondition Guard & Relaxing `public.users`
1. **Preconditions in `0009/forward.sql`**:
   - Abort fail-closed if any of `public.user_identities`, `public.apple_auth_challenges`, `public.apple_revocation_outbox` already exist, or if `public.users` / `public.refresh_tokens` are missing.
   - `LOCK TABLE public.users IN ACCESS EXCLUSIVE MODE;`
   - Verify `public.users` columns, constraints, and indexes match the exact post-`0008` (`a145a51e`) baseline signature before altering.
2. **Alterations to `public.users`**:
   - Drop `NOT NULL` on `email` and `password_hash`.
   - Drop constraints `ck_users_email_normalized` and `ck_users_password_hash_nonempty`; drop index `public.uq_users_email_lower`.
   - Add updated constraints:
     - `ck_users_email_normalized CHECK (email IS NULL OR (email = lower(btrim(email)) AND length(email) BETWEEN 3 AND 254 AND position('@' IN email) > 1))`
     - `ck_users_password_hash_nonempty CHECK (password_hash IS NULL OR length(password_hash) > 0)`
     - `ck_users_email_password_pair CHECK ((email IS NULL AND password_hash IS NULL) OR (email IS NOT NULL AND password_hash IS NOT NULL))`
   - Create partial unique index:
     - `CREATE UNIQUE INDEX uq_users_email_lower ON public.users (lower(email)) WHERE email IS NOT NULL;`
   - Invariant: pure Apple users have `users.email = NULL` and `users.password_hash = NULL`; their Apple-reported or Hide-My-Email relay address is stored only in `public.user_identities.email`, completely isolated from email+password login (`POST /auth/login`) and email registration (`POST /auth/register`).

### 2.2 Strictly 3 New Tables (+ 1 `IMMUTABLE` Credential Validator)

1. **`public.is_valid_apple_revocation_credentials(creds jsonb) RETURNS boolean`** (`LANGUAGE sql IMMUTABLE STRICT`):
   - Enforces the exact same key and ciphertext-envelope contract as `public.apple_revocation_outbox`:
     - `jsonb_typeof(creds) = 'object' AND creds <> '{}'::jsonb`
     - `NOT EXISTS` any `(k, v)` in `jsonb_each(creds)` where `length(btrim(k)) NOT BETWEEN 1 AND 255 OR k <> btrim(k) OR jsonb_typeof(v) <> 'string' OR (v #>> '{}') !~ '^v1:[A-Za-z0-9._-]{1,64}:[A-Za-z0-9_-]{16}:[A-Za-z0-9_-]+$' OR char_length(v #>> '{}') NOT BETWEEN 44 AND 8192`.

2. **`public.user_identities`** (`id BIGSERIAL PRIMARY KEY` creates `public.user_identities_id_seq`):
   - `id BIGSERIAL PRIMARY KEY`
   - `user_id TEXT NOT NULL REFERENCES public.users(user_id) ON DELETE CASCADE`
   - `provider VARCHAR(32) NOT NULL` (`CONSTRAINT ck_user_identities_provider CHECK (provider IN ('apple'))`)
   - `provider_subject TEXT NOT NULL` (`CONSTRAINT ck_user_identities_subject_nonempty CHECK (length(btrim(provider_subject)) BETWEEN 1 AND 255 AND provider_subject = btrim(provider_subject))`)
   - `email TEXT NULL` (`CONSTRAINT ck_user_identities_email_normalized CHECK (email IS NULL OR (email = lower(btrim(email)) AND length(email) BETWEEN 3 AND 254 AND position('@' IN email) > 1))`)
   - `revocation_credentials JSONB NOT NULL` — non-empty JSON object mapping each verified `apple_client_id` (`aud`) to its encrypted Apple `refresh_token` envelope (`v1:<kid>:<nonce>:<ct>`), preventing multi-audience logins/relinks from overwriting an earlier audience's live revocation token.
   - `created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()`
   - `updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()`
   - Constraints:
     - `CONSTRAINT uq_user_identities_provider_subject UNIQUE (provider, provider_subject)`
     - `CONSTRAINT uq_user_identities_user_provider UNIQUE (user_id, provider)`
     - `CONSTRAINT ck_user_identities_credentials_valid CHECK (public.is_valid_apple_revocation_credentials(revocation_credentials))`

3. **`public.apple_auth_challenges`** (single-use anti-replay nonce table):
   - `nonce_hash CHAR(64) PRIMARY KEY` (`CONSTRAINT ck_apple_challenges_nonce_hash_hex CHECK (nonce_hash ~ '^[0-9a-f]{64}$')`)
   - `purpose VARCHAR(16) NOT NULL` (`CONSTRAINT ck_apple_challenges_purpose CHECK (purpose IN ('login', 'link'))`)
   - `user_id TEXT NULL REFERENCES public.users(user_id) ON DELETE CASCADE`
   - `expires_at TIMESTAMPTZ NOT NULL`
   - `consumed_at TIMESTAMPTZ NULL`
   - `created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()`
   - Constraints:
     - `CONSTRAINT ck_apple_challenges_purpose_user CHECK ((purpose = 'login' AND user_id IS NULL) OR (purpose = 'link' AND user_id IS NOT NULL))`
     - `CONSTRAINT ck_apple_challenges_time_order CHECK (expires_at > created_at)`
   - Indexes:
     - `CREATE INDEX idx_apple_auth_challenges_expires_at ON public.apple_auth_challenges (expires_at) WHERE consumed_at IS NULL;`
     - `CREATE INDEX idx_apple_auth_challenges_user_id ON public.apple_auth_challenges (user_id) WHERE user_id IS NOT NULL;`

4. **`public.apple_revocation_outbox`** (no FK to `users`, because the `users` row is deleted in the same transaction; `id UUID PRIMARY KEY` with **NO** unique constraint on `(user_id, apple_client_id)`, so deletion and any concurrent late code-exchange handoff each append distinct `id UUID` rows without colliding):
   - `id UUID PRIMARY KEY`
   - `user_id TEXT NOT NULL` (`CONSTRAINT ck_apple_outbox_user_id CHECK (user_id ~ '^usr_[0-9a-f]{32}$')`)
   - `provider VARCHAR(32) NOT NULL DEFAULT 'apple'` (`CONSTRAINT ck_apple_outbox_provider CHECK (provider IN ('apple'))`)
   - `apple_client_id TEXT NOT NULL` (`CONSTRAINT ck_apple_outbox_client_id_nonempty CHECK (length(btrim(apple_client_id)) BETWEEN 1 AND 255 AND apple_client_id = btrim(apple_client_id))`)
   - `token_ciphertext TEXT NULL`
   - `status VARCHAR(32) NOT NULL DEFAULT 'pending_retry'` (`CONSTRAINT ck_apple_outbox_status CHECK (status IN ('pending_retry', 'succeeded', 'dead_letter'))`)
   - `attempt_count INTEGER NOT NULL DEFAULT 0` (`CONSTRAINT ck_apple_outbox_attempt_count CHECK (attempt_count >= 0)`)
   - `lease_token UUID NULL`
   - `lease_expires_at TIMESTAMPTZ NULL`
   - `next_retry_at TIMESTAMPTZ NULL`
   - `last_http_status INTEGER NULL` (`CONSTRAINT ck_apple_outbox_last_http_status CHECK (last_http_status IS NULL OR last_http_status BETWEEN 100 AND 599)`)
   - `last_error_code TEXT NULL` (`CONSTRAINT ck_apple_outbox_last_error_code_len CHECK (last_error_code IS NULL OR length(last_error_code) BETWEEN 1 AND 128)`)
   - `created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()`
   - `updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()`
   - Constraints:
     - `CONSTRAINT ck_apple_outbox_ciphertext_state CHECK ((status = 'succeeded' AND token_ciphertext IS NULL) OR (status IN ('pending_retry', 'dead_letter') AND token_ciphertext IS NOT NULL AND token_ciphertext ~ '^v1:[A-Za-z0-9._-]{1,64}:[A-Za-z0-9_-]{16}:[A-Za-z0-9_-]+$' AND char_length(token_ciphertext) BETWEEN 44 AND 8192))`
     - `CONSTRAINT ck_apple_outbox_lease_pair CHECK ((lease_token IS NULL AND lease_expires_at IS NULL) OR (lease_token IS NOT NULL AND lease_expires_at IS NOT NULL))`
     - `CONSTRAINT ck_apple_outbox_state_schedule CHECK ((status = 'pending_retry' AND next_retry_at IS NOT NULL) OR (status IN ('succeeded', 'dead_letter') AND lease_token IS NULL AND lease_expires_at IS NULL AND next_retry_at IS NULL))`
   - Index:
     - `CREATE INDEX idx_apple_revocation_outbox_due ON public.apple_revocation_outbox (next_retry_at, created_at) WHERE status = 'pending_retry';`

### 2.3 Cutover Discipline (`0009` Forward & Rollback), Lock Order & Fail-Closed Guard
- **Mandatory staged forward cutover (`WP-B1 -> WP-B2`, preventing un-enqueued cascading deletes and scheduler lock starvation)**:
  1. Apply `0009/forward.sql` while keeping `APPLE_AUTH_ENABLED=false` across all running processes (schema is strictly backward-compatible for `WP-B1` email+password handlers).
  2. Roll out `WP-B2` API binaries/containers across ALL instances (still with `APPLE_AUTH_ENABLED=false`) and drain ALL remaining `WP-B1` `DELETE /auth/account` handlers to zero (so no `WP-B1` handler can cascade-delete `public.user_identities` without writing `public.apple_revocation_outbox`).
  3. Stop the standalone `WP-B1` `scheduler_main` process and confirm its singleton advisory lock (`SCHEDULER_LOCK_KEY` via `pg_try_advisory_lock`) is released — `WP-B1` and `WP-B2` share `SCHEDULER_LOCK_KEY`, and if `WP-B1` still holds that lock, a newly started `WP-B2` `scheduler_main` logs and exits immediately instead of running the Apple outbox worker.
  4. Start the `WP-B2` `scheduler_main` process (with `APPLE_AUTH_ENABLED=true` and `APPLE_*` credentials) and verify its `SCHEDULER_LOCK_KEY` acquisition and Apple outbox worker readiness before moving on.
  5. Only after steps 2–4 are verified complete, enable `APPLE_AUTH_ENABLED=true` on all `WP-B2` API instances.
- **Mandatory offline rollback procedure** (documented in `0009/README.md`, mirroring `0008` quiesced cutover):
  1. Stop API ingress and wait for all in-flight API requests (including any concurrent code-exchange / deletion requests) to drain completely.
  2. Stop the standalone scheduler process (`scheduler_main`) so no worker races reconciliation or DDL.
  3. Drain or securely export/hand off ALL unresolved outbox obligations (`status IN ('pending_retry', 'dead_letter')`) and revoke any active `public.user_identities` grants if discontinuing Apple auth.
  4. Run `0009/rollback.sql`.
- **Lock order (`users`-first, preventing `40P01` deadlocks)**:
  1. `LOCK TABLE public.users IN ACCESS EXCLUSIVE MODE;`
  2. `LOCK TABLE public.refresh_tokens IN ACCESS EXCLUSIVE MODE;`
  3. `LOCK TABLE public.user_identities IN ACCESS EXCLUSIVE MODE;`
  4. `LOCK TABLE public.apple_auth_challenges IN ACCESS EXCLUSIVE MODE;`
  5. `LOCK TABLE public.apple_revocation_outbox IN ACCESS EXCLUSIVE MODE;`
  6. `LOCK TABLE public.user_training_sets IN SHARE ROW EXCLUSIVE MODE;`
- **Two-tier fail-closed guard**:
  1. If any **unresolved** outbox rows exist (`status IN ('pending_retry', 'dead_letter')`): **unconditionally abort** unless BOTH `kline.rollback_confirm = 'ALLOW_DROP_POPULATED_APPLE_AUTH'` AND `kline.rollback_discard_unresolved_revocations = 'CONFIRM_DISCARD_UNRESOLVED_APPLE_REVOCATIONS'` are explicitly set. Standard populated rollback confirmation NEVER silently drops either `pending_retry` or `dead_letter` revocation credentials.
  2. If any passwordless `public.users`, `public.user_identities`, `public.apple_auth_challenges`, or `succeeded` `public.apple_revocation_outbox` rows exist: abort unless `kline.rollback_confirm = 'ALLOW_DROP_POPULATED_APPLE_AUTH'` is set.
- **Confirmed cleanup & exact schema restoration**:
  - Delete `public.user_training_sets` rows owned by passwordless users (`email IS NULL OR password_hash IS NULL`), then delete those passwordless `public.users` rows (cascading their refresh tokens, identities, and link challenges) while preserving email+password users and their leases.
  - Drop tables & function strictly (`DROP TABLE public.apple_revocation_outbox; DROP TABLE public.apple_auth_challenges; DROP TABLE public.user_identities; DROP FUNCTION public.is_valid_apple_revocation_credentials(jsonb);`).
  - Restore `public.users` to exact `a145a51e` shape (drop partial index `public.uq_users_email_lower`, drop `ck_users_email_password_pair` + nullable checks, `SET NOT NULL` on `email` & `password_hash`, recreate `ck_users_email_normalized`, `ck_users_password_hash_nonempty`, and non-partial `uq_users_email_lower`).

---

## 3. Cryptography, Single-Origin Transport & Config (`backend/app/config.py`, `backend/app/apple_auth.py`)

### 3.1 Configuration & Fail-Closed Startup Rules (`backend/app/config.py`)
New environment variables (all covered symmetrically in `backend/.env.example` and `test_env_example_coverage.py`):
- `APPLE_AUTH_ENABLED` (`bool`, default `false`)
- `APPLE_ISSUER` (`str`, default `"https://appleid.apple.com"`; validated non-empty HTTPS URL)
- `APPLE_ALLOWED_AUDIENCES` (comma-separated bundle/service IDs, default empty; max 8 distinct IDs)
- `APPLE_ALLOWED_ORIGIN` (`str`, default `"https://appleid.apple.com"`; `https://` with host and no path/query/fragment/userinfo)
- `APPLE_JWKS_URL` (`str`, default `"https://appleid.apple.com/auth/keys"`)
- `APPLE_TOKEN_URL` (`str`, default `"https://appleid.apple.com/auth/token"`)
- `APPLE_REVOKE_URL` (`str`, default `"https://appleid.apple.com/auth/revoke"`)
- `APPLE_TEAM_ID` (`Optional[str]`, default `None`)
- `APPLE_KEY_ID` (`Optional[str]`, default `None`)
- `APPLE_PRIVATE_KEY_PEM` (`Optional[str]`, default `None`; supports `\n` escapes; parsed as EC P-256 private key)
- `APPLE_TOKEN_ENCRYPTION_KEYS` (`Optional[str]`, default `None`; `kid1:secret1,kid2:secret2`, `kid` matching `^[A-Za-z0-9._-]{1,64}$`, raw UTF-8 or `b64:`/`hex:` decoded key >= 32 bytes, non-weak)
- `APPLE_TOKEN_ENCRYPTION_ACTIVE_KEY_ID` (`Optional[str]`, default `None`; must match a key ID in `APPLE_TOKEN_ENCRYPTION_KEYS`)
- `APPLE_CHALLENGE_TTL_SECONDS` (`int`, default `300`, range `30..900`)
- `APPLE_JWKS_CACHE_TTL_SECONDS` (`int`, default `300`, range `60..3600`)
- `APPLE_HTTP_TIMEOUT_SECONDS` (`int`, default `10`, range `1..30`)
- `APPLE_HTTP_MAX_INFLIGHT` (`int`, default `8`, range `1..64`)
- `APPLE_REVOCATION_POLL_INTERVAL_SECONDS` (`int`, default `15`, range `1..300`)
- `APPLE_REVOCATION_LEASE_SECONDS` (`int`, default `60`, range `15..600`)
- `APPLE_REVOCATION_MAX_ATTEMPTS` (`int`, default `8`, range `1..50`)

Validation invariants (active in **BOTH** `strict` and `legacy_compat` modes):
- `APPLE_ALLOWED_ORIGIN`, `APPLE_JWKS_URL`, `APPLE_TOKEN_URL`, and `APPLE_REVOKE_URL` MUST always satisfy `https://`, no userinfo/fragment, and identical `(scheme, host.lower(), effective_port)` to `APPLE_ALLOWED_ORIGIN`.
- Whenever `APPLE_TOKEN_ENCRYPTION_KEYS` or `APPLE_TOKEN_ENCRYPTION_ACTIVE_KEY_ID` is set, validate full keyring syntax, >= 32-byte key entropy, non-weak keys, active-key membership, and reject reuse of `AUTH_JWT_SECRET` material.
- When `APPLE_AUTH_ENABLED=true`:
  - **Require durable DB backing (`DATABASE_URL` non-empty)**: refuse to start Apple auth against `InMemoryAuthRepository`.
  - Require non-empty `AUTH_JWT_SECRET`, `APPLE_ALLOWED_AUDIENCES` (`1..8` entries), `APPLE_TEAM_ID`, `APPLE_KEY_ID`, valid P-256 `APPLE_PRIVATE_KEY_PEM`, and valid encryption keyring.
- **Never** expose or read any static JWKS injection env var.

### 3.2 Envelope Encryption (`AppleTokenCipher`)
- Uses `cryptography`: `HKDF(algorithm=hashes.SHA256(), length=32, salt=nonce, info=b"kline-trainer:apple-token:v1:" + kid.encode("ascii"))` + `AESGCM(derived_key)`.
- `nonce = secrets.token_bytes(12)` (96-bit CSPRNG per encryption).
- `aad = f"v1|{kid}|apple_refresh_token|{user_id}|{apple_client_id}".encode("utf-8")`.
- Envelope encoding: `v1:<kid>:<urlsafe_b64_nopad(nonce)>:<urlsafe_b64_nopad(ct_and_tag)>`, asserted to satisfy `44 <= len(env) <= 8192` and exact DB regex.
- Decryption extracts `kid`, resolves master key from keyring (supporting zero-downtime key rotation), recomputes HKDF + AAD, and fails closed (`AppleTokenDecryptionError`) on unknown `kid`, malformed envelope, or GCM tag mismatch.

### 3.3 Single-Origin Pinning, True End-to-End Async Deadline & Clean Exit (`SingleOriginHttpsClient`)
- Implemented strictly with Python stdlib `asyncio` (`asyncio.open_connection(..., ssl=ssl_context, server_hostname=host)`) + `asyncio.timeout(APPLE_HTTP_TIMEOUT_SECONDS)` over HTTP/1.1 (`Connection: close`, supporting both `Content-Length` and `Transfer-Encoding: chunked`), gated by a bounded `asyncio.Semaphore` / non-blocking slot acquisition (`APPLE_HTTP_MAX_INFLIGHT`).
- **Bounded non-blocking DNS resolution & resolved-IP dialing**: if `host` is not already a numeric IP literal, acquire 1 permit non-blockingly from a per-client bounded DNS resolver `BoundedSlot(APPLE_HTTP_MAX_INFLIGHT)` **before** spawning a dedicated `daemon=True` resolver thread (NOT `concurrent.futures.ThreadPoolExecutor`, whose non-daemon worker queues block Python `atexit` on slow DNS!).
  1. The DNS permit MUST be acquired non-blockingly before spawning the thread (if exhausted, fail fast with retryable `AppleTransportCapacityError`, bounding worst-case concurrent resolver threads strictly to `APPLE_HTTP_MAX_INFLIGHT` even under stalled OS DNS); the permit is released ONLY inside the resolver thread's own `finally:` block (never on caller timeout/cancellation) so timed-out lookups cannot leak unbounded threads.
  2. When dialing a non-IP hostname, resolve the vetted address family IP list inside the bounded helper and pass the **resolved IP** to `asyncio.open_connection(host=resolved_ip, port=port, ssl=ssl_context, server_hostname=original_host)` while writing HTTP `Host: <original_host>` (or `<original_host>:<port>` when non-default) so TLS SNI/certificate verification uses `original_host` without triggering a second unguarded executor `getaddrinfo()` inside `loop.create_connection`.
  3. One unified `async with asyncio.timeout(APPLE_HTTP_TIMEOUT_SECONDS):` bounds DNS lookup, TCP connect, TLS handshake, request write, EVERY redirect hop, header reads, and slow-drip chunk reads end-to-end.
  4. Cancelling the task or closing the process aborts immediately without waiting on hung threads or keeping non-daemon executor pools alive at Python exit.
  5. Direct socket connection ignores `HTTP_PROXY`/`HTTPS_PROXY` environment variables.
- Before dialing the initial URL AND before dialing every redirect `Location`:
  1. Resolve relative `Location` against current URL, then parse and require `scheme == "https"`, non-empty hostname, no `@` userinfo, no fragment, and `(scheme, host.lower(), effective_port) == allowed_origin`.
  2. Enforce max 3 redirect hops.
  3. On `POST` requests, allow redirects **only** for `307` and `308` (preserving method and form body); reject `301`, `302`, `303` as transport errors (forbid `POST`→`GET` downgrade).
  4. Enforce streaming body read capped at `256 KiB` (JWKS) / `64 KiB` (token & revoke), aborting immediately on `Content-Length > cap` or streamed bytes `> cap`.
- Constructor-only test dependency injection (`ssl_context`, `allowed_origin`, URLs) allows tests to verify against a local self-signed TLS HTTPS `ThreadingHTTPServer` without ever weakening production checks or adding env-var backdoors.

### 3.4 RS256 JWKS Verification & Unified Subject-Bound ES256 Code Exchange
- `_verify_apple_rs256_jwt(token, *, allowed_audiences, require_nonce)`:
  - Read unverified JWT header (`alg`, `kid`). Reject anything other than `alg == "RS256"` and non-empty `kid`.
  - Fetch JWKS from `APPLE_JWKS_URL` (cached up to `APPLE_JWKS_CACHE_TTL_SECONDS`). If `kid` is absent from cache, trigger at most one forced refresh gated by a `30s` cooldown lock. Only RSA keys (`kty == "RSA"`, `alg` absent or `"RS256"`) are accepted.
  - Decode & verify via `jwt.decode(..., algorithms=["RS256"], audience=allowed_audiences, issuer=apple_issuer, leeway=30, options={"require": required_claims})`.
  - Explicitly enforce scalar string `aud` membership (`isinstance(claims["aud"], str) and claims["aud"] in allowed_audiences`), rejecting list `aud` arrays even when PyJWT would accept an array containing an allowed audience.
- `verify_identity_token(identity_token, expected_nonce)`:
  - Calls `_verify_apple_rs256_jwt(..., allowed_audiences=self.allowed_audiences, require_nonce=True)` requiring `["iss", "sub", "aud", "exp", "iat", "nonce"]`.
  - Enforces `hmac.compare_digest(claims["nonce"], expected_nonce)`, non-empty `sub` (`<= 255`), and optional normalized `email`.
- `exchange_authorization_code(authorization_code, *, client_id, expected_subject, expected_nonce=None)`:
  - `client_id` MUST equal the verified scalar `aud` claim from `identity_token`.
  - Mint fresh ES256 `client_secret` (`alg="ES256"`, header `{"kid": apple_key_id}`, claims `{"iss": apple_team_id, "iat": now, "exp": now + 300, "aud": apple_issuer, "sub": client_id}`).
  - `POST` `application/x-www-form-urlencoded` to `APPLE_TOKEN_URL` via `SingleOriginHttpsClient`.
  - **Unified exchange-token claim policy (anti-code-swap invariant)**:
    - Parse JSON response; require non-empty `refresh_token` AND non-empty `id_token`.
    - Verify `id_token` via `_verify_apple_rs256_jwt(..., allowed_audiences=(client_id,), require_nonce=False)` requiring `["iss", "sub", "aud", "exp", "iat"]` and exact scalar `aud == client_id` (plus if `nonce` claim is present in the exchange `id_token` and `expected_nonce` is provided, require `hmac.compare_digest(claims["nonce"], expected_nonce)`).
    - Assert `hmac.compare_digest(exchanged_claims["sub"], expected_subject)`. Reject missing `id_token`, list/wrong `aud`, or mismatched `sub` with `AppleTokenExchangeAuthError` (`401 unauthorized`) and NEVER persist the returned `refresh_token`.
- `revoke_refresh_token(refresh_token, *, client_id)`:
  - `POST` `application/x-www-form-urlencoded` (`token`, `token_type_hint=refresh_token`, `client_id`, fresh ES256 `client_secret`) to `APPLE_REVOKE_URL` via `SingleOriginHttpsClient`.

---

## 4. Endpoints, Concurrency & Outbox Protocol

### 4.1 Error Precedence & OpenAPI `1.7`
- OpenAPI `info.version` and FastAPI `app.version` bump `"1.6" -> "1.7"`.
- `UserProfile` updates: `email` becomes `type: string, format: email, nullable: true`; add `linked_providers: array[string]` (items enum `[apple]`, required on `UserProfile` in `1.7`).
- Add `AppleChallengeRequest`, `AppleChallengeResponse`, `AppleAuthRequest`, `AppleLinkRequest`, `AccountDeletionPendingResponse` (`{"account_deleted": true, "revocation_status": "pending_retry", "outbox_ids": [...]}`), and `AccountDeletionDeadLetterResponse` (`{"account_deleted": true, "revocation_status": "dead_letter", "outbox_ids": [...]}`).
- `DELETE /auth/account` OpenAPI responses:
  - `204`: bodyless (`No Content`).
  - `202`: `$ref: '#/components/schemas/AccountDeletionPendingResponse'`.
  - `200`: `$ref: '#/components/schemas/AccountDeletionDeadLetterResponse'`.
- Add error enum code to `ErrorResponse.error`: `apple_identity_conflict`.
- All `/auth/*` paths pass through `rate_limit_middleware` (`429`) and `AuthBodyLimitMiddleware` (64 KiB cap → `413`) and emit `Cache-Control: no-store`, `Pragma: no-cache`.

### 4.2 Endpoint Flows (Zero DB Locks Across `scrypt` or Remote Apple Calls)

1. **`POST /auth/apple/challenge`**
   - Request: `{"purpose": "login" | "link"}` (`extra="forbid"`).
   - If `purpose == "link"`, require `_require_managed_user` Bearer Access Token (never `legacy_compat` fallback); if `purpose == "login"`, apply auth IP rate limit.
   - Check `APPLE_AUTH_ENABLED` (`503 service_unavailable` if disabled).
   - Generate 32-byte URL-safe nonce, store `sha256(nonce)` in `public.apple_auth_challenges` (`purpose`, `user_id` = `None` or `tenant.user_id`, `expires_at = now + APPLE_CHALLENGE_TTL_SECONDS`).
   - Return `200 OK`: `{"nonce": raw_nonce, "purpose": purpose, "expires_at": "...Z"}`.

2. **`POST /auth/apple`**
   - Request: `{"identity_token": str, "authorization_code": Optional[str], "display_name": Optional[str], "device_info": Optional[str]}` (`extra="forbid"`).
   - Auth-IP rate limit → check `auth_jwt_secret` & `APPLE_AUTH_ENABLED` (`503` if unset/disabled).
   - Verify `identity_token` RS256 signature, `iss`, scalar `aud` (`verified_aud`), `exp`, `iat`, non-empty `sub`, and `nonce` against Apple JWKS (outside DB transactions). Invalid/expired/wrong-aud/wrong-iss/missing-nonce → `401 unauthorized`. JWKS outage/timeout/saturation → `503 service_unavailable`.
   - Atomically consume challenge in DB:
     `UPDATE public.apple_auth_challenges SET consumed_at = $2 WHERE nonce_hash = $1 AND purpose = 'login' AND user_id IS NULL AND consumed_at IS NULL AND expires_at > $2 RETURNING nonce_hash`
     If no row returned → `401 unauthorized` (blocks replay, expired challenges, and `link`-purpose cross-use).
   - Read-only lookup `get_user_by_apple_subject(sub)`:
     - If user exists and `status != 'active'` → `401 unauthorized`.
     - If user does NOT exist and `authorization_code` is None/empty → `422 validation_error` (new Apple accounts MUST exchange an `authorization_code` so at least one revocable credential is persisted).
   - If `authorization_code` provided: call `exchange_authorization_code(code, client_id=verified_aud, expected_subject=sub, expected_nonce=nonce)` outside DB transactions. Invalid code / subject mismatch → `401 unauthorized`; upstream `5xx`/network/timeout/capacity → `503 service_unavailable`.
   - Determine target `user_id` (existing `user_id` or newly generated `usr_<32hex>`), encrypt Apple `refresh_token` (if exchanged) with `AppleTokenCipher.encrypt(..., user_id=target_user_id, apple_client_id=verified_aud)`.
   - Execute `users`-first transaction (`authenticate_or_create_apple_user`):
     - **Existing Apple identity**: lock `public.users` (`FOR KEY SHARE`); if row is missing (deleted concurrently after code exchange!) and a new `refresh_token` was exchanged, commit an outbox row `(target_user_id, verified_aud, encrypted_ct)` to `public.apple_revocation_outbox` (`status='pending_retry'`, `next_retry_at=now`), trigger best-effort foreground revocation (or worker fallback), and return `401 unauthorized`; if `status != 'active'` return `401` without enqueuing. Otherwise lock `public.user_identities` (`FOR UPDATE`), merge `revocation_credentials := revocation_credentials || {verified_aud: new_ct}` when `new_ct` present (preserving credentials from any other audience!), update `email`/`updated_at`, insert `public.refresh_tokens`, return `200 OK`.
     - **New Apple identity**: `INSERT INTO public.users (user_id, email, password_hash, display_name, status)` (`email=NULL, password_hash=NULL`) → `INSERT INTO public.user_identities (..., revocation_credentials={verified_aud: new_ct})` → `INSERT INTO public.refresh_tokens (...)`. If `uq_user_identities_provider_subject` raises `UniqueViolationError` due to concurrent signup-vs-signup or signup-vs-link race: roll back cleanly, look up `('apple', sub)` in `public.user_identities`:
       - **Winner deleted before lookup** (`user_identities` row no longer exists — or exists with its `public.users` row missing on lock): enqueue `(id=uuid4(), user_id=loser_user_id, apple_client_id=verified_aud, token_ciphertext=loser_ciphertext, status='pending_retry', next_retry_at=now)` directly to `public.apple_revocation_outbox` using the loser's already-generated `loser_user_id` (`^usr_[0-9a-f]{32}$`) and matching `(loser_user_id, verified_aud)` AAD `loser_ciphertext` (or `winning_user_id` + re-encrypted ciphertext if found), trigger best-effort foreground revocation (with outbox worker durability fallback), and return `401 unauthorized`.
       - **Winner present**: re-encrypt under `winning_user_id` AAD, lock winning `public.users` row `FOR KEY SHARE`, verify `active`, merge `{verified_aud: reencrypted_ct}` into `user_identities.revocation_credentials`, insert `public.refresh_tokens`, and return `200 OK`.
     - **Identity isolation invariant**: NEVER match or auto-merge against `public.users.email`.

3. **`POST /auth/apple/link`**
   - Require `_require_managed_user` (Bearer Access Token, active user, never `legacy_compat`).
   - Request: `{"password": str, "identity_token": str, "authorization_code": str}` (`extra="forbid"`).
   - Check `APPLE_AUTH_ENABLED` (`503` if disabled).
   - Require `user.password_hash is not None`; verify `body.password` via `scrypt_pool.verify_password` (`503 Retry-After: 1` if pool saturated; `401 {"error": "invalid_credentials"}` if mismatch).
   - Verify `identity_token` RS256 + `nonce` outside DB transactions.
   - Atomically consume `link` challenge bound to `tenant.user_id`:
     `UPDATE public.apple_auth_challenges SET consumed_at = $3 WHERE nonce_hash = $1 AND purpose = 'link' AND user_id = $2 AND consumed_at IS NULL AND expires_at > $3 RETURNING nonce_hash`
     If no row returned → `401 unauthorized`.
   - Call `exchange_authorization_code(code, client_id=verified_aud, expected_subject=sub, expected_nonce=nonce)` outside DB transactions → encrypt `refresh_token` with AAD `(tenant.user_id, verified_aud)`.
   - Single `users`-first transaction:
     1. `SELECT status, password_hash FROM public.users WHERE user_id = $1 FOR UPDATE`.
     2. **Exchange-vs-deletion handoff**: If `users` row is missing (caller deleted their account concurrently while `exchange_authorization_code` was in flight!), commit the newly exchanged `(tenant.user_id, verified_aud, encrypted_ct)` to `public.apple_revocation_outbox` (`status='pending_retry'`, `next_retry_at=now`), trigger best-effort foreground revocation (or worker fallback), and return `401 unauthorized`. If `status != 'active'` or `password_hash IS NULL`, return `401 unauthorized` without enqueuing.
     3. Read caller's own identity first under the `users` lock: `SELECT provider_subject, email, revocation_credentials FROM public.user_identities WHERE user_id = $1 AND provider = 'apple' FOR UPDATE`.
        - If row exists and `provider_subject != sub` → raise `AppleIdentityConflictError` (`409 {"error": "apple_identity_conflict"}`).
        - If row exists and `provider_subject == sub` → idempotently merge `revocation_credentials := revocation_credentials || {verified_aud: new_ct}` and update `email`/`updated_at` (`200 OK`; zero unique-constraint ambiguity!).
     4. Only if caller has no existing `'apple'` row: `INSERT INTO public.user_identities (...)` inside a savepoint. The sole possible unique violation is `uq_user_identities_provider_subject` (link-vs-link or link-vs-signup cross-user race); catch `UniqueViolationError`, roll back savepoint, and raise `AppleIdentityConflictError` (`409 {"error": "apple_identity_conflict"}`).
     5. Return `200 OK` with updated `{"user": UserProfile}`.

4. **`DELETE /auth/account` + Outbox Claim / `lease_token` Fencing + Supervised Worker**
   - Auth, `X-Confirm-Account-Deletion: DELETE`, and `auth_time` freshness (`AUTH_DELETE_REAUTH_MAX_AGE_SECONDS`) checks remain identical to `WP-B1`.
   - Single atomic deletion transaction (`users`-first lock order):
     1. `SELECT status FROM public.users WHERE user_id = $1 FOR UPDATE` (`UserNotFoundError` / `AccountInactiveError` → `401` before touching any child table).
     2. `SELECT revocation_credentials FROM public.user_identities WHERE user_id = $1 AND provider = 'apple' FOR UPDATE`.
     3. `SELECT pg_advisory_xact_lock(hashtextextended('uts:' || $1::text, 0))` → `DELETE FROM public.user_training_sets WHERE user_id = $1`.
     4. `DELETE FROM public.users WHERE user_id = $1 RETURNING user_id` → assert exact 1 deleted row (cascades `refresh_tokens`, `user_identities`, `apple_auth_challenges`).
     5. If an Apple identity existed in step 2, insert one `public.apple_revocation_outbox` row per `(apple_client_id, token_ciphertext)` pair in `revocation_credentials` with `status = 'pending_retry'`, `attempt_count = 0`, `next_retry_at = now`.
   - **Unified Claim + `lease_token` Fencing Protocol (`backend/app/apple_outbox.py`)**:
     - **Disabled pause rule**: When `APPLE_AUTH_ENABLED=false` (or no `AppleAuthService` configured), neither foreground deletion nor the background worker claims or increments `attempt_count`; rows stay safely in `pending_retry` (`attempt_count = 0`) until enabled and are NEVER dead-lettered by a temporary config pause.
     - **Exhausted row & abandoned-lease reconciliation**: Before claiming due rows, the worker atomically transitions ALL rows where `status = 'pending_retry' AND attempt_count >= max_attempts AND (lease_token IS NULL OR lease_expires_at <= now)` directly to `dead_letter` (`lease_token = NULL`, `lease_expires_at = NULL`, `next_retry_at = NULL`, `last_error_code = COALESCE(last_error_code, 'max_attempts_reached')`). This bounds abandoned leases AND ensures lowering `APPLE_REVOCATION_MAX_ATTEMPTS` across a restart cannot strand unleased rows.
     - **Claim (`claim_apple_revocation_outbox` / `claim_due_apple_revocation_outbox` with `FOR UPDATE SKIP LOCKED`)**:
       Eligible iff `status = 'pending_retry' AND next_retry_at <= now AND (lease_token IS NULL OR lease_expires_at <= now) AND attempt_count < max_attempts`.
       Sets `lease_token = uuid4()`, `lease_expires_at = now + lease_ttl`, `attempt_count = attempt_count + 1`, `updated_at = now`. (Worker batch size bounded by available Apple HTTP inflight slots.)
     - Release DB connection before decrypting `token_ciphertext` and calling `POST APPLE_REVOKE_URL`.
     - **At-least-once HTTP semantics**: If an HTTP request exceeds `lease_expires_at` and another worker re-claims the row, the fencing predicate (`WHERE id = $1 AND lease_token = $2 AND status = 'pending_retry'`) guarantees the stale attempt CANNOT overwrite the newer attempt's `succeeded`, `dead_letter`, or newer `lease_token`. Apple `/auth/revoke` is idempotent, so rare duplicate HTTP calls at timeout boundaries are safe and fail-closed on DB state.
     - **Explicit HTTP outcome classification & fenced DB completion (`complete_apple_revocation_attempt`)**:
       - HTTP `200`, `202`, `204` → confirmed revocation: `status = 'succeeded'`, `token_ciphertext = NULL` (scrub ciphertext ONLY on confirmed revocation), `lease_token = NULL`, `lease_expires_at = NULL`, `next_retry_at = NULL`, `last_http_status = status_code`, `last_error_code = NULL`.
       - Retryable failure (network/TLS/timeout/capacity saturation, HTTP `408`/`425`/`429`/`5xx`, or unexpected non-standard `2xx` such as `201`/`203`/`205`–`299`) → if `attempt_count >= max_attempts` transition to `dead_letter` (`lease_token = NULL`, `lease_expires_at = NULL`, `next_retry_at = NULL`, retaining `token_ciphertext`), else stay `pending_retry` with `lease_token = NULL`, `lease_expires_at = NULL`, `next_retry_at = now + backoff` (`min(3600, 30 * 2^(attempt_count - 1))`, honoring bounded integer `Retry-After` up to `3600s`).
       - Terminal non-retryable failure (all other `4xx` including `400`/`401`/`403`/`404`/`405`/`422`, `3xx`/redirect violation, ciphertext decryption failure, missing/invalid EC private key, or single-origin violation) → immediate `status = 'dead_letter'`, `lease_token = NULL`, `lease_expires_at = NULL`, `next_retry_at = NULL`, retaining `token_ciphertext`, recording `last_http_status` and `last_error_code`.
   - **`DELETE /auth/account` Response Mapping (authoritative post-attempt DB state)**:
     - If 0 outbox items enqueued → `204 No Content`.
     - Otherwise, if `APPLE_AUTH_ENABLED=true`, attempt foreground claim+deliver on each enqueued outbox ID (respecting `attempt_count < max_attempts`); **ALWAYS** read authoritative DB statuses for all `outbox_ids` regardless of whether `APPLE_AUTH_ENABLED` is true or false:
       - All rows `status == 'succeeded'` (whether completed by foreground or a winning concurrent worker) → `204 No Content` (bodyless).
       - Any row `status == 'pending_retry'` → `202 Accepted` with `{"account_deleted": true, "revocation_status": "pending_retry", "outbox_ids": [...]}`.
       - All remaining non-succeeded rows `status == 'dead_letter'` (foreground or winning worker) → `200 OK` with `{"account_deleted": true, "revocation_status": "dead_letter", "outbox_ids": [...]}`.
   - **Supervised Worker (`backend/app/scheduler_main.py`) & App Lifespan (`backend/app/main.py`)**:
     - `main.py` lifespan startup schema gate verifies `public.user_training_sets`, `public.users`, `public.refresh_tokens`, `public.user_identities`, `public.apple_auth_challenges`, and `public.apple_revocation_outbox` exist.
     - `scheduler_main.py` loads Apple settings/service when `APPLE_AUTH_ENABLED=true` (reaping/polling only when enabled; challenge pruning runs regardless), verifies `public.user_training_sets`, `public.apple_auth_challenges`, and `public.apple_revocation_outbox` exist, and spawns a supervised `asyncio.Task` running `run_apple_outbox_worker(...)` in BOTH `full` and `reclaim_only` modes.
     - Wait on `block()` (or `asyncio.Event().wait()`) alongside `outbox_task` using `asyncio.wait(..., return_when=FIRST_COMPLETED)` so any worker crash surfaces immediately. Nested `try ... finally` cancels `outbox_task` and awaits bounded drain (`timeout = apple_http_timeout_seconds + 2`), calls `sched.shutdown(wait=False)`, releases `pg_advisory_unlock`, and executes `await pool.close()` without ever bypassing cleanup or hanging process exit.

---

## 5. DDL Snapshot Chain, M0.1 Solution B, Local Compose & CI Sync

### 5.1 Snapshot Chain & `0008` Pinning (`a145a51e`)
- Update 10-table / 3-sequence HEAD artifacts:
  - `backend/sql/schema.sql`
  - `backend/sql/pilot_init.sh` (grant DML on `user_identities`, `apple_auth_challenges`, `apple_revocation_outbox`, and sequence `USAGE, SELECT` on `public.user_identities_id_seq` to `kline_pilot_app`)
  - `backend/qmt_pilot_db.py` (`CONTRACT_VERSION = "1.22"`, `PILOT_REQUIRED_TABLES`, `PILOT_RESET_TABLES`, `_BUSINESS_CATALOG_FINGERPRINT_SQL` covering all 10 tables & owned sequences, regenerated `CANONICAL_BUSINESS_CATALOG_SHA256`)
  - `backend/publish_manifest.py` docstring (`"1.22"`)
  - `backend/tests/fixtures/business_catalog_fingerprint.txt`
  - `docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql` (exact 10-table counts & `schema.sql` MD5)
- Pin `backend/sql/migrations/0008_auth_core/rehearse.sh` post-`0008` baseline/P6b/fingerprint checks to `POST_0008_SHA="a145a51e"` (`git show a145a51e:...`) so `0008` rehearsal never compares against moving HEAD.
- Update `.github/workflows/schema-smoke.yml`:
  - Add `'backend/tests/apple_auth_pg_integration.py'` to `on.pull_request.paths`.
  - Fresh `schema.sql` checks assert 10 application tables and HEAD P6b pass banner.
  - `0008` rehearsal step pins post-`0008` P6b comparison to `git show a145a51e:docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql`.
  - Add `0009` rehearsal step (`a145a51e` base → `0009/forward.sql` → HEAD P6b → populated-rollback-reject → unresolved-outbox-double-confirm-reject → confirmed rollback + `a145a51e` P6b → second `0009/forward.sql` → HEAD P6b).
  - Install `cryptography==51.0.1` in `auth-core-pg-integration` job and run `auth_core_pg_integration.py` AND `apple_auth_pg_integration.py` as separate JUnit XML checks (each asserting `tests > 0`, `0 skipped`, `0 failed`, `0 errored`).

### 5.2 M0.1 Solution B (`"1.21" -> "1.22"`) & Manifest Guards
- Pin `cryptography==51.0.1` identically in `backend/requirements-api.txt` (7 controlled packages), `backend/requirements.txt`, and `backend/requirements-test.txt`. Update `backend/tests/test_requirements_api.py` (`EXPECTED_API_PACKAGES` = 7 packages, assert `"cryptography"` in `requirements-test.txt`, keep `pandas-ta` forbidden in `requirements-api.txt`).
- Governance & backend docs/tests: `docs/governance/m01-schema-versioning-contract.md`, `kline_trainer_modules_v1.4.md`, `backend/tests/test_frozen_contract_texts.py`, `backend/tests/test_qmt_pilot_db.py`, `backend/tests/test_schema.py`, `backend/tests/test_migrations.py`, `backend/tests/test_openapi.py`, `backend/tests/test_env_example_coverage.py`, `backend/tests/test_compose_deployment.py`.
- Allowlisted iOS files (**STRICTLY ONLY these 7 files**):
  1. `ios/Contracts/Sources/KlineTrainerContracts/Models/Models.swift`
  2. `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/CycleFibTimeRulerIntegrationTests.swift`
  3. `ios/Contracts/Tests/KlineTrainerContractsTests/ModelsTests.swift`
  4. `ios/Contracts/Tests/KlineTrainerContractsTests/Render/RenderStateBuilderTests.swift`
  5. `ios/Contracts/Tests/KlineTrainerPersistenceTests/GoldenWavePersistenceRoundtripTests.swift`
  6. `ios/Contracts/Tests/KlineTrainerPersistenceTests/M01MatrixSyncGuardTests.swift`
  7. `ios/Contracts/Tests/KlineTrainerPersistenceTests/PolylinePersistenceRoundtripTests.swift`

### 5.3 Local Compose & `.env.example`
- `backend/docker-compose.yml`:
  - Keep `db` isolated from all `AUTH_*` and `APPLE_*` secrets.
  - Forward non-secret Apple config (`APPLE_ISSUER`, `APPLE_ALLOWED_AUDIENCES`, `APPLE_ALLOWED_ORIGIN`, `APPLE_JWKS_URL`, `APPLE_TOKEN_URL`, `APPLE_REVOKE_URL`, `APPLE_CHALLENGE_TTL_SECONDS`, `APPLE_JWKS_CACHE_TTL_SECONDS`, `APPLE_HTTP_TIMEOUT_SECONDS`, `APPLE_HTTP_MAX_INFLIGHT`, `APPLE_REVOCATION_POLL_INTERVAL_SECONDS`, `APPLE_REVOCATION_LEASE_SECONDS`, `APPLE_REVOCATION_MAX_ATTEMPTS`) with safe defaults, hard-lock `APPLE_AUTH_ENABLED: "false"` in `backend/docker-compose.yml` so host `.env` enabling Apple auth never fails or leaks unforwarded keys, and document that enabling Apple auth in local Compose requires an explicit Compose override file injecting the required `APPLE_*` secrets; **do NOT** auto-pass `APPLE_PRIVATE_KEY_PEM` or `APPLE_TOKEN_ENCRYPTION_KEYS` into the default local `api` container.
- Leave `backend/docker-compose.prod.yml` untouched.
- Document running the standalone scheduler (`python -m app.scheduler_main`) with matching `DATABASE_URL` and `APPLE_*` credentials in `backend/sql/migrations/0009_apple_auth_and_outbox/README.md`.

---

## 6. Verification Matrix
1. **Backend Unit & Local Self-Signed TLS HTTPS Suite** (`cd backend && ../.venv/bin/python -m pytest tests/ -q -rs`):
   - RS256 JWKS validation (valid, bad signature, wrong `alg`, wrong `iss`, wrong `aud`, list `aud`, expired, unknown `kid` single-refresh rotation + cooldown).
   - ES256 client-secret verification + returned `id_token` claim & `sub` binding check (including same-`aud` different-`sub` exchange rejection and missing `id_token` rejection) on local self-signed TLS `ThreadingHTTPServer`.
   - HKDF+AES-256-GCM encryption/decryption/rotation/AAD-tamper rejection.
   - Single-origin pinning & HTTPS-before-redirect blocking (`http://`, cross-origin redirect, `POST` 301/302/303 downgrade, oversized response body, end-to-end deadline across slow-drip/DNS/redirects, bounded DNS semaphore rejection under stalled lookups + resolved-IP dial with `server_hostname` & `Host` header, prompt process exit after slow/aborted call), zero static JWKS env var support.
   - Challenge lifecycle (`login`/`link` isolation, cross-user rejection, replay rejection, TTL expiry).
   - Apple signup/login (Hide My Email repeat login returns same `user_id`, multi-audience credential preservation, zero unverified-email auto-merge, missing `authorization_code` rejected on first signup).
   - Password-verified `POST /auth/apple/link` (wrong password `401`, same-user same-subject idempotent `200`, same-user different-subject `409`, cross-user `409`).
   - Account deletion + Outbox (`204` bodyless foreground/worker `succeeded`, `202` `pending_retry`, `200` `dead_letter`, unexpected `201` non-scrubbing retryable handling, disabled pause NOT burning `attempt_count`, abandoned lease & lowered `max_attempts` reconciliation, worker fencing, `scheduler_main.py` exception-safe `pool.close()`).
   - Requirements pin (7 packages in `requirements-api.txt`, `cryptography` in `requirements-test.txt`, `pandas-ta` forbidden), AST schema 10-table & migration `0009` parity, OpenAPI `1.7`, Compose & `.env.example` coverage, frozen contract `"1.22"`.
2. **Migration Rehearsals (Local Docker PG 15.12)**:
   - `./backend/sql/migrations/0008_auth_core/rehearse.sh` (`a145a51e` pinned).
   - `./backend/sql/migrations/0009_apple_auth_and_outbox/rehearse.sh` (`a145a51e` → forward → valid/invalid ciphertext & JSONB credential tests on both `user_identities` and `apple_revocation_outbox` → populated fail-closed rollback reject → unresolved (`pending_retry` and `dead_letter`) outbox double-confirm reject → confirmed rollback + `a145a51e` P6b → second forward → empty rollback/forward → 10-table catalog fingerprint parity; `0009/README.md` documents both staged forward cutover including `WP-B1` scheduler stop / `SCHEDULER_LOCK_KEY` release and offline rollback cutover).
3. **Live Docker PG 15.12 Concurrency Integration Suites (0-skip JUnit XML)**:
   - `auth_core_pg_integration.py`
   - `apple_auth_pg_integration.py` (concurrent challenge replay, concurrent first-signup race with winning AAD re-encryption, concurrent first-signup race vs simultaneous winner deletion enqueuing `loser_user_id` outbox fallback, concurrent link-vs-link & link-vs-signup races, deterministic new-audience AND same-audience exchange-vs-delete dual-row outbox handoffs, two-audience login + deletion enqueuing both revocations, concurrent foreground/worker `lease_token` fencing, lowered `max_attempts` across restart & abandoned-lease reaping, and end-to-end Apple-enabled `api` → persisted outbox → `scheduler_main` completion against local TLS mock server).
   - `pilot_pg_integration.py`
4. **Local Docker Compose Build & Smoke**:
   - Build `backend/Dockerfile` (`cryptography==51.0.1`), verify `db` has zero secrets, verify `api` starts with `/readyz == 200` and zero production Apple secrets auto-forwarded.
5. **iOS Swift Tests**:
   - `cd ios/Contracts && swift test` (`0 failed`).
6. **Engineering Quality & Strict Diff Audit**:
   - `scripts/quality-check.sh --incremental --python --shell --base origin/main --head HEAD --enforce-mode observe` and `git diff --name-only origin/main HEAD` boundary check.
