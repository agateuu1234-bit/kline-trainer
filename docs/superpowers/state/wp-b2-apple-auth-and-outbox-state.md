# WP-B2 Durable State (`wp-b2-apple-auth-and-outbox`)

## 1. Metadata & Provenance
- **Task ID**: `wp-b2-apple-auth-and-outbox`
- **Package**: `WP-B2` (Track 2, Sign in with Apple RS256 verification, single-use anti-replay challenges, password-verified account linking, and encrypted persistent Apple revocation outbox + background retry worker)
- **Branch**: `feat/wp-b2-apple-auth-and-outbox`
- **Base Commit (`origin/main`)**: `4ca6040aacaaa7c1f7eecfed39a51b3057db5749` (includes PR #288 `WP-B1` @ `a145a51e`, `CONTRACT_VERSION = "1.21"`, `0008_auth_core`)
- **Workflow Level**: `W3 — Full` (`workflow-routing` V1.1.1)
- **Review Tier**: `L3 — Flagship` (`review-routing` V1.8.2; 3 soft / 6 hard rounds per gate)
- **Current Stage**: `pre_pr_review`
- **Authoritative Spec**: `docs/superpowers/specs/2026-12-14-wp-b2-apple-auth-and-outbox-design.md` (`PASS`, Round 5)
- **Authoritative Plan**: `docs/superpowers/plans/2026-12-14-wp-b2-apple-auth-and-outbox.md` (`PASS`, Round 4)
- **AGC Snapshot (local untracked, NEVER commit)**: `.agc/tasks/wp-b2-apple-auth-and-outbox.json`
  - **SHA-256**: `ae4e85a4ca3b1fe2eecc1b742d792cdfef48ba7601e2bc0a0ac8b7b96bf58a4a`
  - **Mode**: `legacy_v1`, `STATUS: RESOLVED` (`work_class: development`, `domains: [backend, security, database]`, `harness: agy`)

## 2. Requirements & Strict Scope Boundaries (`WP-B2`)
- **In Scope**:
  1. Database migration `0009_apple_auth_and_outbox` (strictly 3 new tables: `public.user_identities`, `public.apple_auth_challenges`, `public.apple_revocation_outbox`; 1 new owned sequence `public.user_identities_id_seq`; relax `public.users.email` and `public.users.password_hash` to `NULL` with paired check & partial `uq_users_email_lower`).
  2. Sole new runtime dependency `cryptography==51.0.1` (7 controlled packages in `backend/requirements-api.txt`, synced with `requirements.txt`, `requirements-test.txt`, `test_requirements_api.py`; `pandas-ta` remains forbidden).
  3. Single-origin pinning & HTTPS-before-redirect transport (`backend/app/apple_auth.py`) using stdlib `http.client.HTTPSConnection` (zero `httpx` runtime dependency), unified across `APPLE_JWKS_URL`, `APPLE_TOKEN_URL`, `APPLE_REVOKE_URL` in all modes; no static JWKS env var injection.
  4. Envelope encryption (HKDF-SHA256 + AES-256-GCM) with independent rotatable keyring (`APPLE_TOKEN_ENCRYPTION_KEYS` / `APPLE_TOKEN_ENCRYPTION_ACTIVE_KEY_ID`, never `AUTH_JWT_SECRET`).
  5. Auth endpoints + OpenAPI `1.7`: `POST /auth/apple/challenge`, `POST /auth/apple`, `POST /auth/apple/link`, and extended `DELETE /auth/account` (single `users`-first tx asserting 1 deleted `users` row before outbox enqueue; single claim + `lease_token` fencing protocol; `204` / `202 pending_retry` / `200 dead_letter`; never noop).
  6. Supervised outbox drain + challenge cleanup worker in `backend/app/scheduler_main.py` (exception-safe `finally` never bypassing `pool.close()`).
  7. Full DDL snapshot chain (`schema.sql`, `pilot_init.sh`, `qmt_pilot_db.py` `1.22`, `publish_manifest.py`, `business_catalog_fingerprint.txt`, `2026-08-24-qmt-nas-p6b-schema-shape-check.sql`), `0008/rehearse.sh` & `.github/workflows/schema-smoke.yml` pinned to `a145a51e` for post-`0008`, M0.1 Solution B (`"1.21" -> "1.22"`, strictly 7 allowlisted iOS files), local `docker-compose.yml` & `.env.example`, and local PG 15.12 + self-signed TLS HTTPS verification.
- **Explicit Non-Goals (Hard Red Lines)**:
  - **NO** `sync_*` tables, `sync_settled_seq`, `sync_state_seq`, or `/sync/*` endpoints (`WP-B3`/`WP-B4`).
  - **NEVER** edit `backend/docker-compose.prod.yml`, `backend/DEPLOY_CLOUD.md`, `docs/runbooks/2026-08-24-qmt-nas-deployment.md`, or production/NAS test sections (`WP-B5`).
  - **ZERO** new cash spend; zero calls to live Apple servers.
  - **ZERO** conflict with Track 1 (`WP-A2`): **NEVER** edit iOS UI, rendering, theme, `.github/scripts/catalyst-*-baseline.txt`, or `project.pbxproj`; edit **ONLY** the 7 fixed M0.1 Solution B files on iOS.

## 3. Stage Checklist
- [x] Branch `feat/wp-b2-apple-auth-and-outbox` off `origin/main` (`4ca6040a`), AGC snapshot persisted, `cryptography==51.0.1` verified in `.venv` and `python:3.11.14-slim`
- [x] Write formal Design Spec (`2026-12-14-wp-b2-apple-auth-and-outbox-design.md`) & pass L3 Spec Review (`PASS` Round 5)
- [x] Write formal Implementation Plan (`2026-12-14-wp-b2-apple-auth-and-outbox.md`) & pass L3 Plan Review (`PASS` Round 4)
- [x] Implement Tasks 1–8 with TDD (`ac364d76`, `02770c41`, `590ad1de`, `897b9496`, `bb578345`, `0593f3cb`, `575c6fc4`, `01f5a80d`, `64f1093c`, `58814acb`) & Round 1 L3 remediation (`8ccb7f25`, `44af64ed`, `445ad375`)
- [x] Run full verification (`pytest`, `0008/rehearse.sh`, `0009/rehearse.sh`, live PG 15.12 integration suites, Compose smoke, iOS `swift test`, `quality-check.sh --shell`)
- [ ] Pass L3 Pre-PR Review & open PR with disclaimer + non-dev Chinese acceptance checklist

## 4. Independent Review Records (L3 — Flagship)
- **OMP Preflight (`2026-12-14`)**: `omp/19.1.1` verified at `/opt/homebrew/bin/omp`; paid API env vars (`OPENAI_API_KEY`, `MOONSHOT_API_KEY`, `KIMI_API_KEY`, `KIMI_CODE_API_KEY`, `OPENCODE_API_KEY`, `ANTHROPIC_API_KEY`, `GEMINI_API_KEY`, `OPENROUTER_API_KEY`) all unset. Primary L3 candidate: `codex_sol_high` (`openai-codex/gpt-6.2-sol`, `effort=high`); standby fallback: `kimi_k31_pro_max`; exceptional escalation: `codex_astra_max`.

### 4.1 Spec Review
- Reviewer: `codex_sol_high` (`omp` CLI, `openai-codex/gpt-6.2-sol`, `effort=high`, read-only)
- Budget: `3 soft / 6 hard` (explicit Round 4 extension `4 / 4 / 6` authorized to close 3 remaining Round 3 Major findings: first-signup conflict vs deletion fallback & outbox cardinality, bounded DNS semaphore + resolved-IP dial, and two-phase `WP-B1 -> WP-B2` forward cutover).
- Rounds:
  - Round 1 (Draft v1): `CHANGES_REQUIRED` — 10 findings (closed in Draft v2).
  - Round 2 (Draft v2): `CHANGES_REQUIRED` — 8 findings (6 closed in Draft v3; 2 partially refined).
  - Round 3 (Draft v3): `CHANGES_REQUIRED` — 3 remaining Major findings (closed in Draft v4):
    1. First-signup race vs simultaneous winner deletion (`loser_user_id` outbox fallback & non-unique `(user_id, apple_client_id)` outbox rows).
    2. Bounded DNS resolver semaphore & direct resolved-IP dialing (`server_hostname=original_host`).
    3. Explicit two-phase `WP-B1 -> WP-B2` forward cutover (`APPLE_AUTH_ENABLED=false` -> drain `WP-B1` delete handlers -> enable).
  - Round 4 (Draft v4): `CHANGES_REQUIRED` — 2 of 3 closed (`signup/delete race`, `DNS capacity`); 1 remaining Major finding (`scheduler_main.py` singleton `SCHEDULER_LOCK_KEY` requires stopping `WP-B1` scheduler & confirming `WP-B2` scheduler startup before enabling `APPLE_AUTH_ENABLED=true`).
  - Round 5 (Draft v5): `PASS` — Round 4 finding closed (`scheduler_main.py` singleton `SCHEDULER_LOCK_KEY` stop/start sequencing before enabling Apple auth). No unresolved blockers.
- Runtime observed: `openai-codex/gpt-6.2-sol` (`read`/`grep` activity, `ERRORS: []`, temporary raw JSONL/stderr/prompt captures deleted).
- Status: `PASS` (`5 / 5 / 6`)

### 4.2 Plan Review
- Reviewer: `codex_sol_high` (`omp` CLI, `openai-codex/gpt-6.2-sol`, `effort=high`, read-only)
- Rounds:
  - Round 1 (Plan v1): `CHANGES_REQUIRED` — 6 findings (all resolved in Plan v2):
    1. Restored exact 19 Spec §3.1 config variables (`APPLE_ALLOWED_AUDIENCES`, `APPLE_TOKEN_ENCRYPTION_KEYS` + `APPLE_TOKEN_ENCRYPTION_ACTIVE_KEY_ID`, `DATABASE_URL`/`AUTH_JWT_SECRET` startup guards, JWT-secret keyring reuse guard in both modes).
    2. Corrected `/auth/apple/link` field `password` & unconditional `authorization_code`, added shared `UserProfile.linked_providers` + nullable `email` coverage across existing session/profile routes, and assigned `AppleAuthService` lifecycle wiring to `main.py` lifespan.
    3. Moved `.github/workflows/schema-smoke.yml` `apple_auth_pg_integration.py` wiring to Task 8, pinned all 4 `0008/rehearse.sh` inputs (`qmt_pilot_db.py`, `SCHEMA_SQL`, `P6B_SQL`, `CATALOG_FIXTURE`) to `a145a51e`, and added explicit RED runs for Tasks 4–7.
    4. Specified `SSL_CERT_FILE` TLS trust for `scheduler_main` integration test, separate total-HTTP vs DNS capacity saturation tests, capacity-bounded claims, late-exchange pre-`401` commits, worker-win & mixed-status deletion checks, and bounded worker drain check.
    5. Added active `user_identities` grant revocation on Apple auth discontinuation (`0009/README.md`) and email+password lease preservation verification (`0009/rehearse.sh`).
    6. Explicitly included PG migration ID `0008_auth_core -> 0009_apple_auth_and_outbox` in M0.1 contract/matrix guards plus added-line content diff audit.
  - Round 2 (Plan v2): `CHANGES_REQUIRED` — 5 precision/dependency fixes applied in Plan v3:
    1. Merged M0.1 Solution B (`"1.21" -> "1.22"` + `0009` + 7 iOS files) into Task 2 so `test_frozen_contract_texts.py:569` stays green on every commit.
    2. Moved `set_default_apple_auth_service` / `get_apple_auth_service` registration API into Task 6 ahead of `main.py` lifespan wiring.
    3. Corrected auth-mode wording: Task 3 Apple origin/HTTPS validation runs unconditionally at startup in both `strict` and `legacy_compat`; Task 7 `_require_managed_user` rejects anonymous `legacy_compat` fallback while accepting valid managed Bearer tokens.
    4. Added explicit `cryptography` install check from `requirements-api.txt` alongside `requirements-test.txt` in `.github/workflows/schema-smoke.yml` (`auth-core-pg-integration` job) in Task 8.
    5. Expanded diff boundary check to inspect both `+` and `-` changed hunks (prod/NAS deletions/edits + real vs negative-guard `/sync/` references).
  - Round 3 (Plan v3): `CHANGES_REQUIRED` — 4 of 5 closed (`atomic 1.22/0009 bump`, `registration order`, `CI cryptography pin`, `bidirectional diff audit`); 1 remaining item: Task 3 missing explicit `APPLE_ALLOWED_ORIGIN` no-path/no-query RED cases in both modes with `APPLE_AUTH_ENABLED=false` (+ line 13 pointer `Task 8 -> Task 2`).
  - Round 4 (Plan v4): `PASS` — line 13 pointer & Task 3 unconditional `APPLE_ALLOWED_ORIGIN` path/query/fragment/userinfo validation closed. No unresolved blockers.
- Runtime observed: `openai-codex/gpt-6.2-sol` (`grep`/`read` activity, `ERRORS: []`, temporary raw JSONL/stderr/prompt captures deleted).
- Status: `PASS` (`4 / 4 / 6`)

### 4.3 Pre-PR Review
- Reviewer: `codex_sol_high` (`omp` CLI, `openai-codex/gpt-6.2-sol`, `effort=high`, read-only)
- Budget: `5 / 5 / 6` (Round 5 — explicit 1-round extension authorized via planning turn after Round 4; escalation assessment completed per `review-routing` §4: 4 distinct, verifiable, concrete fixes identified without dispute or unexplained stagnation, keeping Round 6 as reserve so regular `codex_sol_high` remains adequate)
- Rounds:
  - Round 1 (at `d1f3eb55`): `CHANGES_REQUIRED` — 5 Major + 1 Minor findings (all resolved in `8ccb7f25` & `445ad375`):
    1. `[Major]` `backend/app/apple_auth.py` — `SingleOriginHttpsClient._send_once` switched to `_PinnedIpHTTPSConnection(http.client.HTTPSConnection)` dialing pre-resolved IPs directly with `server_hostname=host`, shared `deadline`, incremental `max_bytes` reading, and immediate socket `shutdown`/`close` abort without blocking on TLS `close_notify` (verified by `test_single_origin_client_silent_tls_shutdown_does_not_exceed_deadline`).
    2. `[Major]` `backend/app/auth_repo.py` — Unified claimability via `_is_outbox_claimable` in `InMemoryAuthRepository` and added `AND next_retry_at IS NOT NULL AND next_retry_at <= $2` to `AsyncpgAuthRepository.claim_apple_revocation_outbox_by_ids` so worker-first `429` backoff is never bypassed by foreground by-ID claims (`test_worker_first_429_backoff_skips_foreground_by_id_claim`, `test_pg_10`).
    3. `[Major]` `backend/app/auth_repo.py`, `backend/sql/schema.sql`, `backend/sql/migrations/0009_apple_auth_and_outbox/forward.sql`, `.github/workflows/schema-smoke.yml` — Enforced non-empty `encrypted_refresh_token` (`ValueError`) in repo new-user signup and `link_apple_identity` (allowing returning login without new `authorization_code` when `known_user_id` is resolved), updated `is_valid_apple_revocation_credentials` with `AND EXISTS (SELECT 1 FROM jsonb_each(creds))`, dropped `DEFAULT '{}'::jsonb` on `user_identities.revocation_credentials`, updated CI seed row, and resynced 10-table snapshot chain (`test_apple_empty_refresh_token_rejected_and_returning_user_allowed`, `test_pg_10`).
    4. `[Major]` `backend/sql/migrations/0009_apple_auth_and_outbox/forward.sql` & `rehearse.sh` — Added `SET LOCAL search_path = pg_catalog, public;`, `LOCK TABLE public.users IN ACCESS EXCLUSIVE MODE;`, and exact `a145a51e` symmetric-difference baseline verification across all 7 columns, 6 constraints, and 2 indexes; added drifted-constraint, drifted-index, empty-`{}`, and omitted-column negative rehearsal checks (`26/26` PASS).
    5. `[Major]` `backend/app/apple_outbox.py` — `deliver_outbox_items` spawns explicit `asyncio.create_task`s and cancels/joins incomplete siblings under `except BaseException:` before re-raising (`test_deliver_outbox_cancels_sibling_tasks_on_unexpected_error`).
    6. `[Minor]` `backend/openapi.yaml` — Added `security: [{}, {bearerAuth: []}]` and login/link auth `description` on `POST /auth/apple/challenge` (`test_auth_core_endpoints_and_bodyless_delete_in_openapi_1_6`).
  - Round 2 (at `d18ed2d9`): `CHANGES_REQUIRED` — Round 1 findings verified resolved; raised 3 Major + 2 Minor findings (all resolved in `c705257c`):
    1. `[Major]` `backend/app/apple_auth.py` — Enabled `do_handshake_on_connect=False` under `_sock_lock` publishing `tls_sock` to `active_sock_ref[0]` prior to `tls_sock.do_handshake()`, executed `_send_once_sync` on a daemon thread (`apple-https-io`) retaining `_http_slots` until worker exit, and called `shutdown(socket.SHUT_RDWR)` inside `sock_lock` before `wrap_socket` detaches `raw_sock` (`test_single_origin_client_cancels_stalled_tls_handshake_and_releases_slot_after_exit`).
    2. `[Major]` `backend/app/apple_auth.py` — Verified `expected_content_length` after EOF in `SingleOriginHttpsClient._send_once`, raising `AppleTransportError` (`upstream_transport_error`) on premature EOF so revoke stays `pending_retry` and preserves `token_ciphertext` (`test_truncated_revoke_response_is_retryable_and_retains_outbox_ciphertext`).
    3. `[Major]` `backend/sql/migrations/0009_apple_auth_and_outbox/forward.sql` & `rehearse.sh` — Locked `public.refresh_tokens IN ACCESS EXCLUSIVE MODE` after `public.users`, enforced `con.convalidated`, added exact `refresh_tokens_user_id_fkey ... ON DELETE CASCADE` check, enforced `indisvalid AND indisready` on `public.users` indexes, and added `DB_DRIFT_RT_FK` / `DB_DRIFT_IDX_INVALID` negative rehearsals (`28/28` PASS).
    4. `[Minor]` `backend/app/auth_repo.py` — Rejected blank supplied `encrypted_refresh_token` (`ValueError`) at entry of both `InMemoryAuthRepository.authenticate_or_create_apple_user` and `AsyncpgAuthRepository.authenticate_or_create_apple_user` and inside both signup-race merge branches while preserving `None` for returning login without new code.
    5. `[Minor]` `backend/docker-compose.yml`, `docs/superpowers/specs/2026-12-14-wp-b2-apple-auth-and-outbox-design.md`, `backend/sql/migrations/0009_apple_auth_and_outbox/README.md` — Synchronized wording clarifying `backend/docker-compose.yml` hard-locks `APPLE_AUTH_ENABLED: "false"` and requires an explicit Compose override injecting `APPLE_*` secrets to enable Apple auth locally.
  - Round 3 (at `3edb5904`): `CHANGES_REQUIRED` — Round 2 items 1, 4, 5 closed; raised 3 Major + 1 Minor findings (all resolved in `d9e4994d`):
    1. `[Major]` `backend/app/apple_auth.py` — Enabled `suppress_ragged_eofs=False` on `wrap_socket` so abrupt TLS close without `close_notify` on close-delimited responses raises `SSLEOFError` -> `AppleTransportError` (`pending_retry`, keeping `token_ciphertext`), and enforced strict HTTP/1.1 framing consistency (`Transfer-Encoding` vs `Content-Length`, `resp.chunked`, `resp.length`, `resp.isclosed()`) verified by `test_truncated_and_invalid_framing_responses_stay_pending_retry_with_ciphertext`.
    2. `[Major]` `backend/sql/migrations/0009_apple_auth_and_outbox/forward.sql` & `rehearse.sh` — Removed `AND con.convalidated` filter and projected `con.convalidated AS con_validated` against `(..., true)` baseline tuples so extra `NOT VALID` checks trigger preflight failure; added `DB_DRIFT_NOT_VALID` negative rehearsal (`29/29` PASS).
    3. `[Major]` `backend/app/apple_auth.py` — Wrapped `urlsplit`/`urljoin` `ValueError` and redirect validation into `AppleTransportRedirectError` (`unsafe_redirect` -> `dead_letter`) and mapped unhandled `3xx` (`300..399` except followed `307`/`308` or rejected `POST` `301`/`302`/`303`) to `RevokeTerminalFailure(error_code=f"http_{resp.status}")` (`dead_letter`, preserving ciphertext and worker survival), verified by `test_redirect_boundary_and_unhandled_3xx_dead_letter_without_stopping_worker`.
    4. `[Minor]` `backend/sql/migrations/0009_apple_auth_and_outbox/README.md` — Replaced ignored `--mode full` with `STORAGE_BACKEND=local SCHEDULER_MODE=full TRAINING_SETS_DIR=/abs/path/to/training_sets ... python -m app.scheduler_main` and documented `reclaim_only` (`STORAGE_BACKEND=s3`) distinction.
  - Round 4 (at `11857815`): `CHANGES_REQUIRED` — Round 3 items 2 & 4 closed; items 1 & 3 re-opened on edge cases + 2 new Major findings (all resolved in `89226502`):
    1. `[Major]` `backend/app/apple_auth.py` — Replaced Python `http.client` chunk reader with `_read_chunked_body_strict` enforcing exact hex chunk lengths, byte counts, `\r\n` terminators, and complete chunk trailer termination (`\r\n`), and validated `Transfer-Encoding`/`Content-Length` framing on `204`/`304` responses (`204` rejects any `Transfer-Encoding` or non-zero `Content-Length`), verified by `test_truncated_and_invalid_framing_responses_stay_pending_retry_with_ciphertext` & `test_valid_204_and_complete_chunked_200_with_trailer_confirm_succeeded`.
    2. `[Major]` `backend/app/apple_auth.py` & `backend/tests/test_apple_auth.py` — Enforced printable ASCII URL validation in `_parse_https_url` (`0x21 <= ord(ch) <= 0x7E`, mapping non-ASCII redirect `Location` to `AppleTransportRedirectError` -> `unsafe_redirect`), caught `UnicodeEncodeError` around `conn.putrequest()`/`putheader()`/`endheaders()`, and rewrote `_run_raw_tls_outbox_sequence` to execute all items in a single concurrent `deliver_outbox_items` batch (`test_redirect_boundary_and_unhandled_3xx_dead_letter_without_stopping_worker`).
    3. `[Major]` `backend/app/apple_auth.py` — Added `_parse_strict_nonneg_int` and ASCII `isascii() and isdigit()` check in `_parse_retry_after` (handling Unicode digits like `'²'`), `_sanitize_error_code` (printable ASCII 1..128 bytes preventing NUL `\x00` / control-char DB errors), and strict `100 <= resp.status <= 599` gating in `_send_once` and `revoke_refresh_token` (`test_malformed_retry_after_and_nul_error_code_sanitized_in_revoke`, `test_pg_11_restricted_runtime_role_and_malformed_metadata_persistence`).
    4. `[Major]` `backend/sql/migrations/0009_apple_auth_and_outbox/forward.sql`, `backend/sql/pilot_init.sh`, `README.md`, `rehearse.sh`, `apple_auth_pg_integration.py` — Added idempotent least-privilege grant propagation in `forward.sql` for existing non-superuser/non-owner roles holding explicit full DML on `public.users` & `public.refresh_tokens`, added `GRANT EXECUTE` in `pilot_init.sh`, updated `README.md` cutover step 1, added `rehearse_app_role` / `rehearse_ro_role` checks in `rehearse.sh` (`31/31` PASS), and added `test_pg_11_restricted_runtime_role_and_malformed_metadata_persistence`.
  - Round 5: `PENDING`

## 5. Verification Evidence Log
- `cryptography==51.0.1` wheel preflight (`2026-12-14`): installed in `.venv` (`Python 3.11.15`) and verified in `python:3.11.14-slim@sha256:c8271b1f627d0068857dce5b53e14a9558603b527e46f1f901722f935b786a39` (`--no-cache-dir --only-binary=:all:`) with `PyJWT==2.10.1` (`RS256` JWKS + `ES256` signing + `HKDF` + `AESGCM`).
- **Full Backend Unit/Contract Suite (`89226502`)**: `cd backend && ../.venv/bin/python -m pytest tests/ -q` -> `1434 passed, 29 skipped, 1 warning in 168.41s` (29 skips are Linux-only `util-linux flock`/`dash`/`/proc` checks in `tests/test_nas_expose_watchdog_flock.py` on macOS).
- **Live PG 15.12 Integration Suites (`89226502`)**:
  - `tests/pilot_pg_integration.py` (`docker-compose.pilot.yml`): `9 passed, 0 skipped, 0 failed, 0 errors` (`5.41s`, `/tmp/pilot-pg-pytest.xml`).
  - `tests/auth_core_pg_integration.py`: `6 passed, 0 skipped, 0 failed, 0 errors` (`1.29s`, `/tmp/auth-core-pg-pytest.xml`).
  - `tests/apple_auth_pg_integration.py` (ephemeral `postgres:15.12` + `schema.sql` + local self-signed TLS HTTPS server + standalone `python -m app.scheduler_main` subprocess without `AUTH_JWT_SECRET`, incl. `test_pg_10` & `test_pg_11` restricted non-superuser runtime role + malformed metadata): `10 passed, 0 skipped, 0 failed, 0 errors` (`7.92s`, `/tmp/apple-auth-pg-pytest.xml`).
- **Migration Rehearsals & Snapshot Sync (`89226502`)**:
  - `./backend/sql/migrations/0008_auth_core/rehearse.sh`: `PASS` (`20/20` assertions, post-`0008` P6b pinned to `a145a51e`, `7` tables).
  - `./backend/sql/migrations/0009_apple_auth_and_outbox/rehearse.sh`: `PASS` (`31/31` assertions, drifted-baseline preflight incl. `DB_DRIFT_NOT_VALID`, `DB_DRIFT_RT_FK` & `DB_DRIFT_IDX_INVALID` + `forward` + `rehearse_app_role`/`rehearse_ro_role` least-privilege checks + `{}`/null/plaintext constraint checks -> two-level rollback -> `re-forward`, `10` tables + `1` owned sequence, `CANONICAL_BUSINESS_CATALOG_SHA256 = c9c7b5530ff415191eeb66fc186502ba263bf71f3ee50be70510e6d49755a59a`, `schema.sql md5 = 5d8b8ec7c262db0a8c1b53fdd78c4e9c`).
- **Local Docker Compose Smoke (`445ad375`; zero functional edits in `backend/docker-compose.yml` since)**: `backend/docker-compose.yml` image build + DB schema load + `/readyz` HTTP `200` (`{"status":"ok","database":"asyncpg_ok","storage":"local_ok"}`); `docker inspect` confirmed `db` has zero `APPLE_*`/`AUTH_*` env vars and `api` has `APPLE_AUTH_ENABLED=false` with zero leaked `APPLE_PRIVATE_KEY_PEM`/`APPLE_TOKEN_ENCRYPTION_KEYS` from host shell (`docker compose down -v` torn down cleanly).
- **iOS Contracts & Persistence (`8ccb7f25`; zero files under `ios/` modified since `8ccb7f25`)**: `cd ios/Contracts && swift test --scratch-path /tmp/kt-swift-build` -> `2693 tests in 322 suites passed` (`.build` dir absent).
- **Quality & Boundary Audits (`89226502`)**: `./scripts/quality-check.sh --shell` -> exit 0 (`blocking=0`; `shellcheck 0.11.0`; `ruff` binary not installed locally in `.venv`/host PATH, reported honestly); 57-file `git diff --name-status origin/main...HEAD` boundary audit verified (strictly 7 allowlisted iOS files, zero prod/NAS/baseline/`0008/forward.sql`/`.agc/` changes, zero `/sync/*` or `sync_*` additions).
