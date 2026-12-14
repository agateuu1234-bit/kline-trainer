# WP-B2 Implementation Plan (v4): Sign in with Apple (RS256), Single-Use Challenges, Account Linking & Encrypted Persistent Revocation Outbox (`0009_apple_auth_and_outbox`)

> **For agentic workers:** Execute every task strictly in TDD order (`RED failing test -> minimal implementation -> GREEN verification`), obeying every scope boundary and invariant in `docs/superpowers/specs/2026-12-14-wp-b2-apple-auth-and-outbox-design.md` (Approved Draft v5, L3 Spec Review `PASS`).

**Goal:** Deliver `WP-B2` pure-backend Sign in with Apple (`RS256` JWKS verification, single-use replay-protected `login`/`link` challenges, password-verified identity linking, encrypted Apple refresh token storage and persistent `apple_revocation_outbox` + supervised retry/reaping worker under App Store 5.1.1(v)), 3-table migration `0009_apple_auth_and_outbox`, `a145a51e`-pinned `0008` rehearsal & CI, 10-table snapshot sync (`CONTRACT_VERSION = "1.22"`), M0.1 Solution B (`"1.21" -> "1.22"` and PG migration `"0008_auth_core" -> "0009_apple_auth_and_outbox"`), local Docker Compose / `.env.example` sync, and full local PostgreSQL 15.12 + self-signed TLS HTTPS verification.

**Branch & Scope Boundaries:**
- Branch: `feat/wp-b2-apple-auth-and-outbox` off `origin/main` (`4ca6040a`, PR #288 `WP-B1` @ `a145a51e`).
- **Explicit Non-Goals (HARD STOP):**
  - NO `sync_*` tables, `sync_settled_seq`, `sync_state_seq`, or `/sync/*` endpoints (`WP-B3` / `WP-B4`).
  - NEVER modify `backend/docker-compose.prod.yml`, `backend/DEPLOY_CLOUD.md`, `docs/runbooks/2026-08-24-qmt-nas-deployment.md`, or production/NAS sections (`WP-B5`).
  - ZERO cash spend; ZERO live Apple network calls.
  - ZERO conflict with Track 1 (`WP-A2`): NEVER modify iOS UI, rendering, theme, `.github/scripts/catalyst-*-baseline.txt`, or `project.pbxproj`; on iOS edit **ONLY** the 7 fixed M0.1 Solution B files listed in Task 2.
  - Note on `0008/forward.sql`: NEVER edit historical `0008/forward.sql` (`users.email` / `password_hash` NOT NULL); update `test_migrations.py` so `0008` checks its historical `a145a51e` contract while `0009` checks HEAD `schema.sql` parity.

---

## Task 1: Runtime Dependency `cryptography==51.0.1` (`TDD`)

**Files:**
- Tests first: `backend/tests/test_requirements_api.py`
- Modify: `backend/requirements-api.txt`, `backend/requirements.txt`, `backend/requirements-test.txt`

**Step 1.1 (RED):**
- Update `backend/tests/test_requirements_api.py` so `EXPECTED_API_PACKAGES` expects **7** controlled packages including `cryptography==51.0.1`, verifies `cryptography==51.0.1` in `requirements.txt` and `requirements-test.txt`, forbids `httpx` in `requirements-api.txt`/`requirements.txt`, and preserves the `pandas-ta` exclusion guard in `requirements-api.txt`.
- **RED verify:** `cd backend && ../.venv/bin/python -m pytest tests/test_requirements_api.py -q -rs` fails on missing `cryptography==51.0.1`.

**Step 1.2 (Implement & GREEN):**
- Pin `cryptography==51.0.1` identically in `backend/requirements-api.txt`, `backend/requirements.txt`, and `backend/requirements-test.txt` (verified against `python:3.11.14-slim@sha256:c8271b1f627d0068857dce5b53e14a9558603b527e46f1f901722f935b786a39` with `--no-cache-dir --only-binary=:all:` + `PyJWT==2.10.1`).
- **GREEN verify:** `cd backend && ../.venv/bin/python -m pytest tests/test_requirements_api.py -q -rs`.
- **Commit:** `chore(deps): pin cryptography==51.0.1 for WP-B2 Apple auth`

---

## Task 2: Database Migration `0009_apple_auth_and_outbox`, 10-Table Snapshots, `0008` Pinning (`a145a51e`), & M0.1 Solution B (`1.22` / `0009`) (`TDD`)

**Files:**
- Tests first: `backend/tests/test_migrations.py`, `backend/tests/test_schema.py`, `backend/tests/test_qmt_pilot_db.py`, `backend/tests/test_training_set_ddl_no_drift.py`, `backend/tests/test_frozen_contract_texts.py`
- Create: `backend/sql/migrations/0009_apple_auth_and_outbox/{forward.sql,rollback.sql,rehearse.sh,README.md}`
- Modify: `backend/sql/schema.sql`, `backend/sql/pilot_init.sh`, `backend/qmt_pilot_db.py`, `backend/publish_manifest.py` (docstring only), `backend/tests/fixtures/business_catalog_fingerprint.txt`, `docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql`
- Modify: `backend/sql/migrations/0008_auth_core/rehearse.sh`, `.github/workflows/schema-smoke.yml` (HEAD 10-table & `a145a51e`-pinned `0008` & `0009` rehearsal; `apple_auth_pg_integration.py` trigger + step lands in Task 8 when the file exists!)
- Modify M0.1 Solution B docs & STRICTLY ONLY the 7 allowlisted iOS files atomically in this task (since `test_frozen_contract_texts.py` checks `qmt_pilot_db.CONTRACT_VERSION`, governance docs, and Swift `Models.swift` together!):
  - Docs: `docs/governance/m01-schema-versioning-contract.md`, `kline_trainer_modules_v1.4.md`
  - iOS allowlist (7 files ONLY):
    1. `ios/Contracts/Sources/KlineTrainerContracts/Models/Models.swift`
    2. `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/CycleFibTimeRulerIntegrationTests.swift`
    3. `ios/Contracts/Tests/KlineTrainerContractsTests/ModelsTests.swift`
    4. `ios/Contracts/Tests/KlineTrainerContractsTests/Render/RenderStateBuilderTests.swift`
    5. `ios/Contracts/Tests/KlineTrainerPersistenceTests/GoldenWavePersistenceRoundtripTests.swift`
    6. `ios/Contracts/Tests/KlineTrainerPersistenceTests/M01MatrixSyncGuardTests.swift`
    7. `ios/Contracts/Tests/KlineTrainerPersistenceTests/PolylinePersistenceRoundtripTests.swift`

**Step 2.1 (RED):**
- Update `test_migrations.py`, `test_schema.py`, `test_qmt_pilot_db.py`, `test_frozen_contract_texts.py`:
  - `test_migrations.py`: `0008` keeps `a145a51e` historical `users` NOT NULL assertions; `0009/forward.sql` fails closed on pre-existing `user_identities`/`apple_auth_challenges`/`apple_revocation_outbox`/`is_valid_apple_revocation_credentials`, requires exact `a145a51e` `users`/`refresh_tokens`/`user_training_sets` baseline, creates exact Spec §2.1–2.2 DDL (`public.is_valid_apple_revocation_credentials(jsonb)` IMMUTABLE function, nullable `users.email`/`password_hash` + `ck_users_email_password_pair` + partial `uq_users_email_lower`, `public.user_identities` + `public.user_identities_id_seq`, `public.apple_auth_challenges`, `public.apple_revocation_outbox` without FK to `users` and without `(user_id, apple_client_id)` uniqueness); `0009/rollback.sql` uses `users -> refresh_tokens -> user_identities -> apple_auth_challenges -> apple_revocation_outbox` `ACCESS EXCLUSIVE` + `user_training_sets` `SHARE ROW EXCLUSIVE` lock order and two-tier confirmation (`kline.rollback_confirm = 'ALLOW_DROP_POPULATED_APPLE_AUTH'` + `kline.rollback_discard_unresolved_revocations = 'CONFIRM_DISCARD_UNRESOLVED_APPLE_REVOCATIONS'` for `pending_retry`/`dead_letter`), deleting passwordless users (`email IS NULL OR password_hash IS NULL`) and their `user_training_sets` leases while preserving email+password users and their leases.
  - `test_schema.py` & `test_qmt_pilot_db.py`: assert 10 business tables + 2 pilot tables (`PILOT_REQUIRED_TABLES` has 12 total), `PILOT_RESET_TABLES` preserves `users`-first order (`public.users -> public.refresh_tokens -> public.user_identities -> public.apple_auth_challenges -> public.apple_revocation_outbox -> public.user_training_sets -> public.training_sets -> public.stocks -> public.klines -> public.stock_coverage -> public.pilot_stock_source`), `_BUSINESS_CATALOG_FINGERPRINT_SQL` covers 10 business tables and 3 owned sequences (`klines_id_seq`, `training_sets_id_seq`, `user_identities_id_seq`), `CONTRACT_VERSION == "1.22"`, and `pilot_init.sh` grants for `kline_pilot_app` (`SELECT, INSERT, UPDATE, DELETE` on the 3 new tables; `USAGE, SELECT` on `public.user_identities_id_seq`).
  - `test_frozen_contract_texts.py`: asserts `"1.22"` and PG migration `"0009_apple_auth_and_outbox"` across `qmt_pilot_db.py`, `m01-schema-versioning-contract.md`, `kline_trainer_modules_v1.4.md`, and Swift `Models.swift` (leaving SQLite/GRDB/Swift subversions untouched).
- **RED verify:** `cd backend && ../.venv/bin/python -m pytest tests/test_migrations.py tests/test_schema.py tests/test_qmt_pilot_db.py tests/test_training_set_ddl_no_drift.py tests/test_frozen_contract_texts.py -q -rs`.

**Step 2.2 (Implement DB, Snapshot Chain, Cutover Runbook, CI & M0.1 Solution B):**
- PostgreSQL regex portability: avoid `{23,8192}` quantifier (PG errors > 255); use `~ '^v1:[A-Za-z0-9._-]{1,64}:[A-Za-z0-9_-]{16}:[A-Za-z0-9_-]+$' AND char_length(...) BETWEEN 44 AND 8192` identically in both `public.is_valid_apple_revocation_credentials(jsonb)` and `ck_apple_outbox_ciphertext_state`.
- Bump `"1.21" -> "1.22"` AND PG migration `"0008_auth_core" -> "0009_apple_auth_and_outbox"` (while keeping SQLite `PRAGMA user_version = 3`, GRDB `0012_v1.19_trainingset_clock`, Swift model `1.6`, and P2 journal `v2` unchanged!) across `docs/governance/m01-schema-versioning-contract.md`, `kline_trainer_modules_v1.4.md`, `backend/qmt_pilot_db.py`, `backend/publish_manifest.py`, and STRICTLY ONLY the 7 allowlisted iOS files (`Models.swift` + 6 test files including `M01MatrixSyncGuardTests.swift`).
- Hermetically anchor `0008/rehearse.sh` to `POST_0008_SHA="a145a51e"` by extracting ALL 4 post-`0008` comparison inputs from `git show a145a51e:...` into `${TMP_DIR}` (`SCHEMA_SQL`, `P6B_SQL`, `CATALOG_FIXTURE`, AND `qmt_pilot_db.py` for `_BUSINESS_CATALOG_FINGERPRINT_SQL` + `CANONICAL_BUSINESS_CATALOG_SHA256`), so `0008/rehearse.sh` has zero moving-HEAD dependencies. Update `.github/workflows/schema-smoke.yml` likewise (`a145a51e` P6b for `0008` step, 10 tables & HEAD P6b for HEAD step, plus `0009` rehearsal step).
- Author `0009/README.md` documenting BOTH:
  - **Staged Forward Cutover (`WP-B1 -> WP-B2`)**: (1) apply `0009/forward.sql` with `APPLE_AUTH_ENABLED=false` -> (2) roll out `WP-B2` API with `APPLE_AUTH_ENABLED=false` & drain all `WP-B1` `DELETE /auth/account` handlers to zero -> (3) stop `WP-B1` `scheduler_main` & verify `SCHEDULER_LOCK_KEY` release -> (4) start `WP-B2` `scheduler_main` (`APPLE_AUTH_ENABLED=true`) & verify `SCHEDULER_LOCK_KEY` + outbox worker readiness -> (5) enable `APPLE_AUTH_ENABLED=true` on API instances.
  - **Quiesced Rollback Cutover**: stop API ingress & drain -> stop `scheduler_main` -> drain/export/hand off all `pending_retry`/`dead_letter` obligations AND revoke active Apple grants in `public.user_identities` before dropping the table when discontinuing Apple auth -> run `0009/rollback.sql`.
- Author `0009/rehearse.sh` testing `a145a51e` base -> `0009/forward.sql` -> HEAD P6b -> valid/invalid ciphertext & JSONB credential constraint checks -> populated rollback fail-closed reject -> `pending_retry` & `dead_letter` double-confirm reject -> confirmed rollback preserving seeded email+password `users` & their `refresh_tokens`/`user_training_sets` leases while removing passwordless Apple accounts/tables + `a145a51e` P6b -> second forward -> empty rollback/forward -> 10-table catalog fingerprint parity.
- Sync exact `CANONICAL_BUSINESS_CATALOG_SHA256`, `business_catalog_fingerprint.txt`, and `docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql` MD5 + counts against live PG 15.12.
- **GREEN verify:** `cd backend && ../.venv/bin/python -m pytest tests/test_migrations.py tests/test_schema.py tests/test_qmt_pilot_db.py tests/test_training_set_ddl_no_drift.py tests/test_frozen_contract_texts.py -q -rs`, `cd ios/Contracts && swift test`, `./backend/sql/migrations/0008_auth_core/rehearse.sh`, and `./backend/sql/migrations/0009_apple_auth_and_outbox/rehearse.sh`.
- **Commit:** `feat(db,m01): add 0009_apple_auth_and_outbox migration, 1.22 snapshots, and M0.1 sync`

---

## Task 3: Apple Configuration (Exact 19 Spec Variables), Fail-Closed Guards, `.env.example` & Local Compose (`TDD`)

**Files:**
- Tests first: `backend/tests/test_env_example_coverage.py`, `backend/tests/test_compose_deployment.py`, `backend/tests/test_auth_config_and_jwt.py`
- Modify: `backend/app/config.py`, `backend/.env.example`, `backend/docker-compose.yml`

**Step 3.1 (RED):**
- Add tests covering the **exact 19 Spec §3.1 variables**:
  - `APPLE_AUTH_ENABLED` (`bool`, default `false`)
  - `APPLE_ISSUER` (`str`, default `"https://appleid.apple.com"`)
  - `APPLE_ALLOWED_AUDIENCES` (comma-separated bundle/service IDs, default empty; `1..8` when enabled, max `8`)
  - `APPLE_ALLOWED_ORIGIN` (`str`, default `"https://appleid.apple.com"`)
  - `APPLE_JWKS_URL`, `APPLE_TOKEN_URL`, `APPLE_REVOKE_URL`
  - `APPLE_TEAM_ID`, `APPLE_KEY_ID`, `APPLE_PRIVATE_KEY_PEM` (supports `\n` escapes; EC P-256)
  - `APPLE_TOKEN_ENCRYPTION_KEYS` (`kid1:secret1,kid2:secret2`, `kid` `^[A-Za-z0-9._-]{1,64}$`, raw UTF-8 / `b64:` / `hex:` `>= 32` bytes, non-weak)
  - `APPLE_TOKEN_ENCRYPTION_ACTIVE_KEY_ID` (must match a key ID in `APPLE_TOKEN_ENCRYPTION_KEYS`)
  - `APPLE_CHALLENGE_TTL_SECONDS` (`300`, `30..900`)
  - `APPLE_JWKS_CACHE_TTL_SECONDS` (`300`, `60..3600`)
  - `APPLE_HTTP_TIMEOUT_SECONDS` (`10`, `1..30`)
  - `APPLE_HTTP_MAX_INFLIGHT` (`8`, `1..64`)
  - `APPLE_REVOCATION_POLL_INTERVAL_SECONDS` (`15`, `1..300`)
  - `APPLE_REVOCATION_LEASE_SECONDS` (`60`, `15..600`, strictly `>= APPLE_HTTP_TIMEOUT_SECONDS + 2` / safe margin)
  - `APPLE_REVOCATION_MAX_ATTEMPTS` (`8`, `1..50`)
- Fail-closed assertions in **BOTH** `strict` and `legacy_compat` modes:
  - Whenever `APPLE_TOKEN_ENCRYPTION_KEYS` or `APPLE_TOKEN_ENCRYPTION_ACTIVE_KEY_ID` is set (regardless of `APPLE_AUTH_ENABLED` or `AUTH_MODE`), validate full syntax, `>= 32`-byte entropy, non-weak secret, active-key membership, and reject reuse of `AUTH_JWT_SECRET` material.
  - Unconditionally at `AppSettings.from_env()` / startup in **BOTH** `strict` and `legacy_compat` modes (even when `APPLE_AUTH_ENABLED=false`), validate `APPLE_ALLOWED_ORIGIN` (`https://` with non-empty host and **no path, query, fragment, or `@` userinfo** — include explicit RED rejection cases for path/query/fragment/userinfo/non-https in both modes with `APPLE_AUTH_ENABLED=false`), `APPLE_JWKS_URL` / `APPLE_TOKEN_URL` / `APPLE_REVOKE_URL` (`https://`, no userinfo/fragment, identical `(scheme, host.lower(), effective_port)` to `APPLE_ALLOWED_ORIGIN`), and `APPLE_ISSUER` (`https://`).
  - When `APPLE_AUTH_ENABLED=true`: fail closed if `DATABASE_URL` is empty, `AUTH_JWT_SECRET` is empty, `APPLE_ALLOWED_AUDIENCES` is empty (`> 8` also rejected), `APPLE_TEAM_ID` / `APPLE_KEY_ID` / valid EC P-256 `APPLE_PRIVATE_KEY_PEM` missing/invalid, or `APPLE_TOKEN_ENCRYPTION_KEYS` + `APPLE_TOKEN_ENCRYPTION_ACTIVE_KEY_ID` missing/invalid.
  - When `APPLE_AUTH_ENABLED=false`: API starts cleanly with empty `APPLE_ALLOWED_AUDIENCES` / `APPLE_PRIVATE_KEY_PEM` / encryption keys; zero static JWKS env var exists anywhere in config or `.env.example`.
  - `backend/docker-compose.yml` never exposes `AUTH_*` or `APPLE_*` secrets to `db`, and never auto-forwards `APPLE_PRIVATE_KEY_PEM`, `APPLE_TOKEN_ENCRYPTION_KEYS`, or `APPLE_TOKEN_ENCRYPTION_ACTIVE_KEY_ID` to the local `api` container; `docker-compose.prod.yml` untouched.
- **RED verify:** `cd backend && ../.venv/bin/python -m pytest tests/test_env_example_coverage.py tests/test_compose_deployment.py tests/test_auth_config_and_jwt.py -q -rs`.

**Step 3.2 (Implement & GREEN):**
- Implement config fields & validators cleanly in `backend/app/config.py`, `backend/.env.example`, and `backend/docker-compose.yml`.
- **GREEN verify:** Re-run `pytest tests/test_env_example_coverage.py tests/test_compose_deployment.py tests/test_auth_config_and_jwt.py -q -rs`.
- **Commit:** `feat(config): add 19 Apple auth config fields, fail-closed guards, and Compose sync`

---

## Task 4: HKDF+AES-256-GCM Cipher, Single-Origin Transport & RS256/ES256 `AppleAuthService` (`TDD`)

**Files:**
- Tests first: `backend/tests/test_apple_auth.py` (using local ephemeral self-signed TLS `ThreadingHTTPServer` built with `cryptography.x509`)
- Create: `backend/app/apple_auth.py`

**Step 4.1 (RED):**
- Create `backend/tests/test_apple_auth.py` covering:
  - `AppleTokenCipher`: encrypt (`v1:<kid>:<nonce_b64url_16>:<ct_b64url>`), decrypt across multi-key rotation, reject AAD mismatch (`user_id` or `apple_client_id`), tampered GCM tag, malformed envelope, or unknown KID.
  - `SingleOriginHttpsClient`:
    - Block `http://`, `@` userinfo, URL fragment, non-matching origin before initial dial.
    - Block cross-origin `Location` redirect before dialing target; reject `301`/`302`/`303` on `POST`; follow `307`/`308` up to max 3 hops preserving `POST` form body.
    - Enforce `256 KiB` (JWKS) / `64 KiB` (token/revoke) body cap (both `Content-Length` header and streamed chunks).
    - Enforce unified `asyncio.timeout(timeout_seconds)` across DNS lookup, TLS handshake, redirects, and slow-drip chunks.
    - Test **total HTTP inflight saturation** (`max_inflight` active TLS sockets held open -> concurrent request fails fast with `AppleTransportCapacityError`) **separately** from **DNS resolver saturation** (stalled OS DNS holds `BoundedSlot(max_inflight)` -> fails fast with `AppleTransportCapacityError`, permit released ONLY in `daemon=True` resolver `finally:`; subprocess prompt exit test; non-IP hostnames dial resolved IP with `server_hostname=original_host` + exact `Host` header without secondary `getaddrinfo()`).
    - Default `ssl_context` honors standard Python `SSL_CERT_FILE` via `ssl.create_default_context()` so standalone `scheduler_main` tests verify local TLS certs strictly with zero verification bypass.
  - `AppleAuthService`:
    - RS256 JWKS verification (valid, bad sig, wrong `alg`, wrong `iss`, scalar vs array `aud`, expired `exp`, nonce mismatch, unknown `kid` single forced refresh + `30s` cooldown).
    - ES256 `client_secret` JWT minting (`kid`, `iss=team_id`, `sub=client_id`, `aud=issuer`, `exp <= 300s`) and `/auth/token` exchange (`client_id == verified_aud`): reject missing `id_token`, bad/unverified `id_token`, list/wrong `aud`, `sub` mismatch, or optional `nonce` mismatch before returning/persisting anything.
    - `/auth/revoke` outcome taxonomy: `200`/`202`/`204` -> `RevokeSucceeded`; unexpected `201`/`203` -> retryable `RevokeRetryableFailure`; `408`/`425`/`429`/`5xx`/transport timeout/capacity -> `RevokeRetryableFailure` (`Retry-After` capped at `3600s`); other `4xx`/redirect/cipher/key errors -> `RevokeTerminalFailure`.
- **RED verify:** `cd backend && ../.venv/bin/python -m pytest tests/test_apple_auth.py -q -rs` fails on missing `app.apple_auth`.

**Step 4.2 (Implement & GREEN):**
- Implement `backend/app/apple_auth.py` (`AppleTokenCipher`, `SingleOriginHttpsClient`, `AppleJwksCache`, `AppleAuthService`), with constructor-only test dependency injection (`ssl_context`, `allowed_origin`, URLs, optional DNS lookup hook) and zero env-var overrides.
- **GREEN verify:** `cd backend && ../.venv/bin/python -m pytest tests/test_apple_auth.py -q -rs`.
- **Commit:** `feat(auth): add AppleTokenCipher, single-origin HTTPS client, and RS256/ES256 AppleAuthService`

---

## Task 5: Repository Layer (`InMemoryAuthRepository` & `AsyncpgAuthRepository`) (`TDD`)

**Files:**
- Tests first: `backend/tests/test_auth_repo.py`
- Modify: `backend/app/auth_repo.py`

**Step 5.1 (RED):**
- Extend `backend/tests/test_auth_repo.py` covering `UserRecord.linked_providers` (`tuple[str, ...]`) + nullable `email`/`password_hash` across all existing & new lookups (`/auth/me`, refresh, signup, login, link), plus all new methods on `InMemoryAuthRepository`:
  - `create_apple_challenge` / `consume_apple_challenge` (`login`/`link` isolation, `user_id` check, single-use atomicity, expiry), `prune_expired_apple_challenges`.
  - `get_user_by_apple_subject`.
  - `authenticate_or_create_apple_user` (passwordless signup, repeat login, multi-audience credential merge, missing-user-after-exchange commits outbox handoff before raising deleted error so caller returns `401`, concurrent first-signup conflict with winning `user_id` re-encrypt OR `loser_user_id` outbox fallback when winner already deleted).
  - `link_apple_identity` (caller `'apple'` identity read first under `users` lock -> idempotent same-`sub` merge OR same-user different-`sub` conflict; savepoint insert on unlinked caller catching cross-user `uq_user_identities_provider_subject`; missing-user-after-exchange commits outbox handoff before raising deleted error).
  - `delete_user_account_and_enqueue_apple_revocations` (`users`-first lock -> `user_training_sets` advisory lock & delete -> `DELETE FROM users` -> enqueue 1 row per `(apple_client_id, ct)`).
  - Outbox methods: `reap_abandoned_and_exhausted_apple_outbox`, `claim_apple_revocation_outbox_by_ids`, `claim_due_apple_revocation_outbox` (bounded by explicit `limit` <= available inflight capacity!), `complete_apple_revocation_attempt` (fenced by `id AND lease_token AND status='pending_retry'`), `get_apple_revocation_outbox_statuses`, `count_unresolved_apple_revocation_outbox`, and `enqueue_apple_revocation_handoff`.
- **RED verify:** `cd backend && ../.venv/bin/python -m pytest tests/test_auth_repo.py -q -rs` fails on unimplemented repo interfaces.

**Step 5.2 (Implement & GREEN):**
- Implement dataclasses (`UserRecord.linked_providers`, `AppleChallengeRecord`, `AppleAuthUserResult`, `AppleOutboxItem`), exception classes, and parity implementations in `InMemoryAuthRepository` + `AsyncpgAuthRepository` (reusing `AsyncpgAuthRepository` transaction/lock helpers cleanly). Run immediate live PG sanity check against local PG if Docker is up, with full PG concurrency suite anchored in Task 8.
- **GREEN verify:** `cd backend && ../.venv/bin/python -m pytest tests/test_auth_repo.py tests/test_auth_core.py -q -rs`.
- **Commit:** `feat(repo): implement Apple challenges, identities, and revocation outbox repo operations`

---

## Task 6: Supervised Outbox Worker (`apple_outbox.py`), `scheduler_main.py`, & `main.py` Schema Gate (`TDD`)

**Files:**
- Tests first: `backend/tests/test_apple_outbox.py`, `backend/tests/test_scheduler_modes.py`, `backend/tests/test_api_routes_hardening.py`
- Create: `backend/app/apple_outbox.py`
- Modify: `backend/app/scheduler_main.py`, `backend/app/auth_routes.py` (`_default_apple_auth_service`, `get_apple_auth_service`, `set_default_apple_auth_service` registration API), `backend/app/main.py` (lifespan schema gate + `AppleAuthService` initialization/teardown; keep `version="1.6"` until Task 7)

**Step 6.1 (RED):**
- Add tests in `test_apple_outbox.py`, `test_scheduler_modes.py`, `test_api_routes_hardening.py`:
  - `deliver_outbox_items`: respects `enabled=False` (never claims/increments), claims and decrypts outside DB lock, calls `revoke_refresh_token`, classifies `200`/`202`/`204` (`succeeded`, ciphertext scrubbed), retryable (`201`, `429` `Retry-After` capped `3600s`, `5xx`, transport errors -> `pending_retry` or `dead_letter` at `max_attempts`), terminal (`4xx` non-`408`/`425`/`429`, cipher/key errors -> immediate `dead_letter`).
  - `run_apple_outbox_worker`: claims `limit` strictly `<= remaining available Apple HTTP inflight capacity` (so background worker neither drops due to own saturation nor starves foreground slots); disabled pause prunes challenges without touching outbox `attempt_count`; reaps exhausted & abandoned leases even when `max_attempts` was lowered across restarts.
  - `scheduler_main.py`: verifies `0009` tables exist (`user_training_sets`, `apple_auth_challenges`, `apple_revocation_outbox`), loads Apple settings & builds `AppleAuthService` when `APPLE_AUTH_ENABLED=true` (trusting `SSL_CERT_FILE` naturally via `ssl.create_default_context()`), spawns supervised `outbox_task` in BOTH `full` and `reclaim_only` modes, surfaces worker crash via `FIRST_COMPLETED`, cancels `outbox_task` and awaits bounded worker drain (`timeout = apple_http_timeout_seconds + 2`), closes `AppleAuthService` transport if needed, calls `sched.shutdown(wait=False)`, releases `pg_advisory_unlock`, and always runs `await pool.close()`.
  - `main.py`: lifespan verifies `user_training_sets`, `users`, `refresh_tokens`, `user_identities`, `apple_auth_challenges`, `apple_revocation_outbox`; constructs & registers `AppleAuthService` via `set_default_apple_auth_service(...)` (introduced in `auth_routes.py` in this task!) when `APPLE_AUTH_ENABLED=true` and clears/closes cleanly in lifespan `finally:`.
- **RED verify:** `cd backend && ../.venv/bin/python -m pytest tests/test_apple_outbox.py tests/test_scheduler_modes.py tests/test_api_routes_hardening.py -q -rs` fails on missing `app.apple_outbox` and new gates/wiring.

**Step 6.2 (Implement & GREEN):**
- Implement `backend/app/apple_outbox.py`, add `get_apple_auth_service` / `set_default_apple_auth_service` to `backend/app/auth_routes.py`, and update `backend/app/scheduler_main.py` and `backend/app/main.py` cleanly.
- **GREEN verify:** Re-run `pytest tests/test_apple_outbox.py tests/test_scheduler_modes.py tests/test_api_routes_hardening.py -q -rs`.
- **Commit:** `feat(worker): add Apple revocation outbox delivery, scheduler supervision, and 0009 wiring`

---

## Task 7: Auth HTTP Routes, `UserProfile` Update & OpenAPI `1.7` (`TDD`)

**Files:**
- Tests first: `backend/tests/test_apple_auth_routes.py`, `backend/tests/test_openapi.py`
- Modify: `backend/app/auth_routes.py`, `backend/app/main.py` (`FastAPI(..., version="1.7")`), `backend/openapi.yaml`

**Step 7.1 (RED):**
- Write tests in `backend/tests/test_apple_auth_routes.py` & update `backend/tests/test_openapi.py`:
  - Shared `UserProfile` / `_user_profile_dict`: returns `email: null` for Apple-only accounts and `linked_providers` (`["apple"]` or `[]`) across `/auth/apple`, `/auth/apple/link`, `/auth/refresh`, `/auth/login`, `/auth/register`, and `GET /auth/me`.
  - `POST /auth/apple/challenge`: `purpose="login"` (IP rate limit, `503` if disabled), `purpose="link"` (`_require_managed_user` Bearer Access Token — accepts valid managed Bearer tokens in both `strict` and `legacy_compat` modes while rejecting missing/anonymous `legacy_compat` fallback!), `64 KiB` body limit (`413`).
  - `POST /auth/apple`: local self-signed TLS HTTPS `ThreadingHTTPServer` suite (first signup -> `200`, passwordless user + tokens; missing `authorization_code` on first signup -> `422`; repeat login Hide My Email -> same `user_id`; multi-audience login merges credentials; invalid sig / wrong `aud` / list `aud` / expired / replayed challenge / `link`-purpose challenge -> `401`; JWKS/token outage -> `503`; disabled user -> `401`; zero unverified-email auto-merge with email+password user; late-exchange deletion commits outbox handoff BEFORE returning `401`).
  - `POST /auth/apple/link`: requires `_require_managed_user` Bearer Access Token (rejects missing/anonymous `legacy_compat` fallback), request field **`password`** (`str`, NOT `current_password`) verified via `scrypt_pool` (`401` on mismatch, `503` on saturation), **`authorization_code` required on EVERY call** including idempotent relinks (missing `authorization_code` on relink -> `422`), valid `link` challenge required, same-`sub` relink merges credentials (`200` with `linked_providers: ["apple"]`), same-user different-`sub` -> `409 apple_identity_conflict`, cross-user `sub` -> `409 apple_identity_conflict`, late-exchange deletion commits outbox handoff BEFORE returning `401`.
  - `DELETE /auth/account`: email-only -> `204` bodyless; Apple-linked authoritative DB state after foreground attempt OR concurrent worker winning the fence:
    - All rows `succeeded` (including worker winning fence after slow foreground) -> `204` bodyless;
    - Mixed rows e.g. 1 `succeeded`/`dead_letter` + 1 `pending_retry` (`pending_retry` takes precedence!) -> `202` `{"account_deleted": true, "revocation_status": "pending_retry", "outbox_ids": [...]}`;
    - All non-succeeded rows `dead_letter` -> `200` `{"account_deleted": true, "revocation_status": "dead_letter", "outbox_ids": [...]}`;
    - `APPLE_AUTH_ENABLED=false` -> `202 pending_retry` (`attempt_count` remains `0`).
  - `test_openapi.py`: `openapi.yaml` `info.version == "1.7"` matching `app.version == "1.7"`, `UserProfile` (`email` nullable, `linked_providers` required enum `["apple"]`), `ErrorResponse.error` includes `apple_identity_conflict`, `AppleChallengeRequest`/`Response`, `AppleAuthRequest`, `AppleLinkRequest` (`password`, `identity_token`, `authorization_code` all required), `DELETE /auth/account` `200`/`202`/`204`, zero `/sync/*` paths.
- **RED verify:** `cd backend && ../.venv/bin/python -m pytest tests/test_apple_auth_routes.py tests/test_openapi.py -q -rs` fails on unimplemented routes & OpenAPI `1.7`.

**Step 7.2 (Implement & GREEN):**
- Implement route handlers, request/response Pydantic models (`extra="forbid"`), `_user_profile_dict` updates, `main.py` `version="1.7"`, and `backend/openapi.yaml` `1.7`.
- **GREEN verify:** `cd backend && ../.venv/bin/python -m pytest tests/test_apple_auth_routes.py tests/test_openapi.py tests/test_auth_core.py -q -rs`.
- **Commit:** `feat(api): expose Sign in with Apple routes, UserProfile linked_providers, and OpenAPI 1.7`

---

## Task 8: CI Trigger + `cryptography==51.0.1` Pin Sync & Live PG 15.12 Concurrency Suite (`TDD`)

**Files:**
- New PG integration suite: `backend/tests/apple_auth_pg_integration.py`
- Modify CI: `.github/workflows/schema-smoke.yml` (add `'backend/tests/apple_auth_pg_integration.py'` path filter, explicitly install `cryptography_spec=$(grep -m1 -E '^cryptography==' backend/requirements-api.txt)` alongside `-r backend/requirements-test.txt` in `auth-core-pg-integration`, and add separate 0-skip JUnit XML execution step for `apple_auth_pg_integration.py`)

**Step 8.1 (Implement PG 15.12 Concurrency Suite & CI Trigger):**
- Write `backend/tests/apple_auth_pg_integration.py` (no `test_` prefix so non-PG CI stays 0-skip; verified with `--junitxml` asserting `tests > 0, skipped == 0, failures == 0, errors == 0`) testing against real PG 15.12 + local self-signed TLS `ThreadingHTTPServer`:
  1. Concurrent challenge replay (`10` coroutines racing -> 1 winner).
  2. Concurrent first-signup race (`POST /auth/apple` racing on identical `sub` -> winning AAD re-encryption).
  3. Concurrent first-signup race vs simultaneous winner deletion -> loser persists `loser_user_id` + `loser_ciphertext` to `apple_revocation_outbox`, returns `401`, and worker completes revocation.
  4. Concurrent link-vs-link across two users (`1` `200`, `1` `409`) & link-vs-signup race.
  5. Deterministic exchange-vs-delete handoffs (both new-audience AND same-audience dual-row outbox persistence verifying non-unique outbox rows, `401` response, and complete revocation).
  6. Two-audience login (`aud1`, `aud2`) + `DELETE /auth/account` -> both tokens revoked; mixed-status deletion (`pending_retry` + `dead_letter` -> `202 pending_retry`).
  7. Concurrent foreground vs background `lease_token` fencing (stale lease completion rejected).
  8. Lowered `APPLE_REVOCATION_MAX_ATTEMPTS` across restart & abandoned lease reaping (`dead_letter` transition).
  9. End-to-end Apple-enabled `api` (`POST /auth/apple`, `DELETE /auth/account` under mock `503` -> `202`) -> persisted outbox -> real `scheduler_main` subprocess configured with `SSL_CERT_FILE=<test_ca_pem>` + mock `200` -> outbox `succeeded` + `token_ciphertext IS NULL` + prompt exit.
- **Verify RED->GREEN:** Run live PG `apple_auth_pg_integration.py`, `auth_core_pg_integration.py`, `pilot_pg_integration.py` with `--junitxml` 0-skip assertions.
- **Commit:** `test(pg): add PG 15.12 Apple auth concurrency integration suite and CI trigger`

---

## Independent L3 Review Focus & Final Full Verification Suite
1. **Lock ordering, cutover & fencing**: `users`-first locking across all txns & rollback; staged `WP-B1` scheduler stop + `SCHEDULER_LOCK_KEY` release in `0009/README.md`; `lease_token` fencing; `SSL_CERT_FILE`-trusted TLS without verification bypass.
2. **Full verification**:
   - `cd backend && ../.venv/bin/python -m pytest tests/ -q -rs`
   - `./backend/sql/migrations/0008_auth_core/rehearse.sh` & `./backend/sql/migrations/0009_apple_auth_and_outbox/rehearse.sh`
   - Live Docker PG 15.12 `--junitxml` 0-skip runs: `auth_core_pg_integration.py`, `apple_auth_pg_integration.py`, `pilot_pg_integration.py`
   - Local `docker compose -f backend/docker-compose.yml` build & `/readyz == 200` smoke
   - `cd ios/Contracts && swift test`
   - `scripts/quality-check.sh --incremental --python --shell --base origin/main --head HEAD --enforce-mode observe`
   - **Strict Filename AND Content Boundary Check**:
     - `git diff --name-only origin/main HEAD` free of disallowed paths (`docker-compose.prod.yml`, `DEPLOY_CLOUD.md`, `qmt-nas-deployment.md`, `project.pbxproj`, `catalyst-*-baseline.txt`, `.agc/`, extra iOS files).
     - **Strict Filename AND Diff-Hunk Boundary Audit (`+` and `-` hunks)**:
       - `git diff --name-only origin/main HEAD` free of disallowed paths (`docker-compose.prod.yml`, `DEPLOY_CLOUD.md`, `qmt-nas-deployment.md`, `project.pbxproj`, `catalyst-*-baseline.txt`, `.agc/`, extra iOS files).
       - Inspect full changed hunks (`+` AND `-` lines) in `git diff origin/main HEAD`: confirm zero additions OR deletions affecting production/NAS sections inside modified files, and verify zero real `/sync/` endpoints or `sync_*` DDL/code (distinguishing actual endpoints/DDL from negative-guard test assertions in `test_openapi.py` / `test_schema.py`).
