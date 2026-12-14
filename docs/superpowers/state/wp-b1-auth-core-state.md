# WP-B1 Durable State (`wp-b1-auth-core`)

## 1. Metadata & Provenance
- **Task ID**: `wp-b1-auth-core`
- **Package**: `WP-B1` (Track 2, pure backend email auth core + bounded `scrypt` + Refresh family rotation/reuse revocation + atomic `DELETE /auth/account` + 2-table `0008_auth_core`)
- **Branch**: `feat/wp-b1-auth-core`
- **Base Commit (`origin/main`)**: `e82d4823ba93fb6eebe369e8f03df165531b23e8` (includes PR #284 `9c6069c9` `P0-2`, `CONTRACT_VERSION = "1.20"`)
- **Workflow Level**: `W3 — Full` (`workflow-routing` V1.1.1)
- **Review Tier**: `L3 — Flagship` (`review-routing` V1.8.2; 3 soft / 6 hard rounds per gate)
- **Current Stage**: `verify_and_pre_pr`
- **Authoritative Spec**: `docs/superpowers/specs/2026-12-14-wp-b1-auth-core-design.md` (Draft v4, L3 Spec Review Round 4 `PASS`)
- **Authoritative Plan**: `docs/superpowers/plans/2026-12-14-wp-b1-auth-core.md` (v7 + Option B `/readyz` fix; Plan Review Rounds 1-7 completed, Round 8 waived by user)
- **AGC Snapshot (local untracked, NEVER commit)**: `.agc/tasks/wp-b1-auth-core.json`
  - **SHA-256**: `562db0112383862a86a388d7bd0f7ecd8af900da2f6f72eeda6890a6eb50c0c7`
  - **Mode**: `legacy_v1`, `STATUS: RESOLVED` (`work_class: development`, `domains: [backend, database, security, auth]`, `harness: agy`)

## 2. Requirements & Strict Scope Boundaries (WP-B1)
- **In Scope**:
  1. Pure backend email+password accounts (`public.users`, `public.refresh_tokens`, 0 sequences) in `0008_auth_core`.
  2. Bounded `scrypt` pool (`backend/app/scrypt_pool.py`, stdlib `hashlib.scrypt` + `hmac.compare_digest`, custom fixed-worker daemon thread pool + bounded `collections.deque` under `threading.Condition`, `AUTH_SCRYPT_MAX_WORKERS=2`, `AUTH_SCRYPT_MAX_INFLIGHT=8`, fail-fast `503 Retry-After: 1`, immediate queued deque removal & secret wipe on cancel, running slot retention until finish, zero DB lock held during `scrypt`).
  3. Access Token (HS256, `token_use="access"`, `auth_time`) + Refresh Token (SHA-256 hash, fixed family `expires_at`, reuse-first check committing family revocation before `401`).
  4. 6 OpenAPI 3.0.3 (`1.6`) endpoints: `POST /auth/register`, `POST /auth/login`, `POST /auth/refresh`, `POST /auth/logout`, `GET /auth/me`, bodyless `DELETE /auth/account` (`X-Confirm-Account-Deletion: DELETE` + `AUTH_DELETE_REAUTH_MAX_AGE_SECONDS=300`) + `{user, tokens}` + `503` schemas + bounded IP/`(IP, email)` rate limits + 64 KiB ASGI `/auth/*` body cap.
  5. Old `P0-2` non-managed JWT compatibility (`legacy_compat`, `ALLOW_LEGACY_GET_META=true`) + immediate Access Token invalidation on account deletion + `users`-first global lock order & `pg_advisory_xact_lock(hashtextextended('uts:' || $1::text, 0))` in atomic `DELETE /auth/account`.
  6. Fixed DDL snapshot chain, M0.1 Solution B (`"1.20" -> "1.21"` across docs, backend, and strictly 7 fixed iOS files), `0007/rehearse.sh` & `.github/workflows/schema-smoke.yml` pinned to `9c6069c9`, local `backend/docker-compose.yml` + `.env.example`, and local PG 15.12 + pytest verification.
- **Explicit Non-Goals (Hard Boundaries)**:
  - **NO** Sign in with Apple / JWKS / `user_identities` / `apple_auth_challenges` / `apple_revocation_outbox` / `cryptography` (`WP-B2`).
  - **NO** `sync_*` tables/columns or `/sync/*` endpoints (`WP-B3`/`WP-B4`).
  - **NO edits** to `backend/docker-compose.prod.yml`, `backend/DEPLOY_CLOUD.md`, `docs/runbooks/2026-08-24-qmt-nas-deployment.md`, `backend/sql/migrations/0007_multi_tenant_user_training_sets/README.md`, `backend/requirements*.txt`, or production/NAS ops test sections (`WP-B5`).
  - **NO** edits to Track 1 iOS UI/rendering/drawing/engine, `.github/scripts/catalyst-*-baseline.txt`, or `project.pbxproj` (ONLY the 7 Solution B files).
  - **NEVER** merge frozen branches `feat/wp-a-p0-3a-core` or `feat/p0-3a-auth-and-cross-device-sync-backend`.
  - **STOP** after PR creation & CI checks for human merge confirmation; do NOT auto-merge or deploy to production/NAS.

## 3. Resource & Budget Accounting
- **Cash Spend**: `$0.00` (local Docker PG 15.12 only; zero cloud/VPS/NAS/API spend).
- **New Python Dependencies**: `0` (`requirements-api.txt` and `requirements-test.txt` unchanged).
- **Reviewer Profiles**: Existing ChatGPT Codex (`codex_sol_high`) / Kimi Code (`kimi_k31_pro_max`) subscriptions via `omp`; skip `agy_opus_55_high` unless paid-overages-disabled verified.

## 4. Progress & Work Package Checklist
- [x] `git fetch origin main` & create clean branch `feat/wp-b1-auth-core` off `e82d4823`
- [x] Persist AGC snapshot `.agc/tasks/wp-b1-auth-core.json` (untracked)
- [x] Create durable state file `docs/superpowers/state/wp-b1-auth-core-state.md`
- [x] Write focused Design Spec & pass L3 Spec Review (Round 4 `PASS`, `openai-codex/gpt-6.2-sol`, `high`)
- [x] Write Implementation Plan & pass L3 Plan Review (Rounds 1–7 completed; Option B `/readyz` fix applied & Round 8 waived by user)
- [x] Implement `0008_auth_core` & DDL snapshot chain + pin `0007` CI/rehearsal
- [x] Implement backend auth core (`scrypt_pool`, `auth`, `auth_repo`, `auth_routes`, `routes`, `main`, `rate_limit`, `config`, `lease_repo`)
- [x] Sync OpenAPI `1.6`, local `docker-compose.yml`, `.env.example`, and M0.1 Solution B (`"1.20" -> "1.21"`, 7 iOS files)
- [x] Complete unit tests, `0007/rehearse.sh`, `0008/rehearse.sh`, live PG 15.12 integration tests, compose smoke test, `engineering-quality` check
- [ ] Pass L3 Pre-PR Review & open PR with disclaimer + non-dev Chinese checklist & check CI

## 5. Independent Review Records (L3 — Flagship)

### 5.1 Spec Review
- Status: `PASS` (Round 4 / 3 soft, 6 hard)
- Model / Profile: `openai-codex/gpt-6.2-sol` (`effort=high`, `omp`, read-only)
- Round 1: `CHANGES_REQUIRED` — 7 Major (refresh lock ordering & pre-tx owner discovery, `0008/rollback.sql` populated fail-closed + `rollback_expired` skip-locked, `\Ausr_[0-9a-f]{32}\Z` boundary + `P0-2` non-managed JWT compat, bounded `scrypt` cancellation safety, pre-routing 64 KiB cap & HTTP precedence, OpenAPI `1.6` DTO/413/register atomicity, cohesive `0007` pinning to `9c6069c9` & `schema-smoke.yml` / Compose sync).
- Round 2: `CHANGES_REQUIRED` — 5 Major (queued `scrypt` cancel slot/secret cleanup via custom deque pool, downgrade `AUTH_JWT_SECRET` rotation/hotfix rule, bodyless `DELETE /auth/account` portability + DTO requiredness + `reauth_required` + 6x`413`, ASGI parser boundary scope + TCP `uvicorn` test, pre-`WP-B5` release pin notice).
- Round 3: `CHANGES_REQUIRED` — 4 Major (remove bare TTL+leeway downgrade wait option, `SELECT status ... FOR UPDATE` in delete tx for concurrent double-delete/disable race, forward `AUTH_DELETE_REAUTH_MAX_AGE_SECONDS` in Compose, separate `9c6069c9` release source vs `e82d4823` branch base).
- Round 4: `PASS` — All 4 Round 3 blockers verified closed; zero Critical or Major findings remaining.

### 5.2 Plan Review
- Status: `WAIVED_FINAL_ROUND_BY_USER` (Rounds 1–7 executed via `omp`, `openai-codex/gpt-6.2-sol`, `effort=high`; user selected Option B after Round 7 to apply the 3-line Task 8 `/readyz` `subprocess.run` timeout cap and proceed directly to implementation)
- Round 1–6: Iterated v1 -> v7 closing architectural, DDL, lock-order, auth contract, CI/pytest, Compose, PGPASSWORD, fresh RED JUnit XML (`auth_core_pg_integration.py`), TCP PG readiness, and bounded `EXIT` teardown findings.
- Round 7: `CHANGES_REQUIRED` — 1 sole remaining Major finding (Task 8 `/readyz` `urllib.request.urlopen` wrapped in `subprocess.run([sys.executable, "-c", ...], timeout=min(3.0, rem))`). User approved Option B to fix and begin Tasks 2–8 immediately.

### 5.3 Pre-PR Review
- Status: `IN_PROGRESS` (Round 1 `CHANGES_REQUIRED` @ `dba1709b`, Round 2 `CHANGES_REQUIRED` @ `76263582`; fixes implemented and committed on `HEAD`, Round 3 running against final `HEAD`; final verdict persisted in untracked `.agc/tasks/wp-b1-auth-core.json` and PR description so pushed `HEAD` matches the L3 Pre-PR reviewed SHA)
- Round 1 (`dba1709b`): `CHANGES_REQUIRED` — 8 Major + 1 Minor (`openai-codex/gpt-6.2-sol`, `effort=high`). Findings #2, #7, #8, #9 verified fixed in Round 2; #1, #3, #4, #5, #6 tightened in Round 2 fix commit.
- Round 2 (`76263582`): `CHANGES_REQUIRED` (`openai-codex/gpt-6.2-sol`, `effort=high`) — 5 remaining Round 1 hardening/test items + 1 new Major + 2 new Minors, all fixed:
  1. Still-Open #1 (`auth_core_pg_integration.py`): Switch destructive DB name guard from `.match()`/`$` to `\A...\Z` + `.fullmatch()` in `_db_url()` and `_reset_all()`.
  2. Still-Open #3 (`test_auth_repo.py`): Make `now_fn` return unexpired time before `WHERE token_hash = $1 FOR UPDATE` executes and expired time only after target lock acquisition.
  3. Still-Open #4 (`auth_routes.py`, `test_auth_core.py`): Return `422` `{"error": "validation_error"}` (`no-store`/`no-cache`) on partial disconnect in `AuthBodyLimitMiddleware` without calling downstream app so wrapping `BaseHTTPMiddleware` (`rate_limit_middleware`) never hits `RuntimeError("No response returned.")`; verified directly via assembled `app(...)` ASGI test.
  4. Still-Open #5 (`test_scrypt_pool.py`): Poll synchronously under `pool._cond` without yielding to the asyncio event loop after `future.cancel()` + `release.set()`, proving the worker thread itself detects cancellation, wipes `bytearray`, and skips `scrypt` before `Future.add_done_callback` runs.
  5. Still-Open #6 (`main.py`, `test_auth_core.py`): Restrict `/auth*` `StarletteHTTPException` error codes strictly to OpenAPI `ErrorResponse.enum` and add `@app.exception_handler(Exception)` returning `500` `{"error": "internal_error"}` + `Cache-Control: no-store` + `Pragma: no-cache` on `/auth*` (tested via `TestClient(app, raise_server_exceptions=False)`).
  6. New Major (`auth_repo.py`, `test_auth_repo.py`, `auth_core_pg_integration.py`): Re-read `SELECT status FROM public.users WHERE user_id = $1` AFTER waiting on `rtfam:` / `token_hash FOR UPDATE` while preserving reuse revocation first; covered by live PostgreSQL `pg_locks` barrier test blocking `/auth/refresh` on `rtfam:` while `UPDATE users SET status='disabled'` commits + unit test.
  7. New Minor (`auth_core_pg_integration.py`): Tighten concurrent `POST /training-set/{id}/confirm` assertion from `(200, 401, 409)` to `(200, 401)`.
  8. New Minor (`0008_auth_core/README.md`): Align guard description with exact SQL checks (`public.training_sets` exists + `public.user_training_sets` 8 columns, 6 validated constraints, 4 valid/ready/live indexes incl. `user_training_sets_pkey`).
- Round 3: `PENDING` (runs against new committed `HEAD`).

## 6. Verification Evidence Log (Re-Verified on New Committed `HEAD`)
- Full backend `pytest`: `1325 passed, 29 skipped, 1 warning in 133.55s` (Linux-only `test_nas_expose_watchdog_flock.py` skips expected on macOS; `0 failed`).
- iOS `swift test`: `2665 tests in 317 suites passed` (`0 failed`).
- Live PG 15.12 integration suites (0-skip JUnit gate): `auth_core_pg_integration.py` `5 passed in 1.22s` + `pilot_pg_integration.py` `9 passed in 5.22s` (`0 skipped / 0 failed / 0 errored`).
- Isolated local Compose auth smoke (`-p wp_b1_smoke`): `AUTH_DELETE_REAUTH_MAX_AGE_SECONDS=45` verified inside `api`, `db` isolated from `AUTH_JWT_SECRET`, `/readyz == 200`, register `201` (`no-store`), login `200`, `/training-sets/meta?count=1` `200`, refresh `200` + replay `401` + family `ref2` `401`, re-login + `DELETE /auth/account` (`X-Confirm-Account-Deletion: DELETE`) `204`, old Access Token immediate `401` on `/auth/me` & `/training-sets/meta`.
