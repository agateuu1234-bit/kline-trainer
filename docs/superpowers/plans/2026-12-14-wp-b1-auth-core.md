# WP-B1 Implementation Plan (v7): Email Auth Core, Bounded Scrypt, Refresh Families, Atomic Account Deletion & `0008_auth_core`

> **For agentic workers:** Execute every task strictly in TDD order (`RED failing test -> minimal implementation -> GREEN verification`), obeying every scope boundary in `docs/superpowers/specs/2026-12-14-wp-b1-auth-core-design.md` (v4, L3 Spec Review `PASS`).

**Goal:** Deliver WP-B1 pure backend email+password auth core, bounded stdlib `scrypt` admission pool, HS256 Access Tokens + opaque Refresh Token family rotation/reuse revocation, bodyless atomic `DELETE /auth/account`, 2-table migration `0008_auth_core`, cohesive `9c6069c9` pinning of `0007` rehearsal/CI, M0.1 Solution B (`"1.20" -> "1.21"`), local Docker Compose / `.env.example` sync, and full local PostgreSQL 15.12 verification.

**Branch & Refs:**
- Branch: `feat/wp-b1-auth-core` off `origin/main` review/merge base `e82d4823`.
- Pre-`WP-B5` Cloud/NAS release source remains commit `9c6069c9` (`P0-2`); **never** modify frozen `WP-B5`, `WP-B2`, `WP-B3/B4`, or Track 1 `WP-A1` files, and **never** edit `backend/requirements*.txt`.

---

## Task 1: Python 3.11 Test Environment & Baseline Verification
- `.venv/` provisioned with `/opt/homebrew/bin/python3.11`, `backend/requirements-test.txt`, `asyncpg==0.30.0`, and `uvicorn==0.34.2` (pinned in `backend/requirements-api.txt`, zero changes to `backend/requirements*.txt`).
- **Baseline verify:** `cd backend && ../.venv/bin/python -m pytest tests/ -q -rs` (`1288 passed`, `29` Linux-only watchdog skips on macOS, `0 failed`).

---

## Task 2: Database Migration `0008_auth_core`, 7-Table Snapshots, `0007` Pinning & CI (`TDD`)

**Files:**
- Tests first: `backend/tests/test_migrations.py`, `backend/tests/test_schema.py`, `backend/tests/test_qmt_pilot_db.py`, `backend/tests/test_training_set_ddl_no_drift.py`, `backend/tests/test_backend_tests_workflow_runs_on_every_pr.py`
- Create: `backend/sql/migrations/0008_auth_core/{forward.sql,rollback.sql,rehearse.sh,README.md}`
- Modify: `backend/sql/schema.sql`, `backend/sql/pilot_init.sh`, `backend/qmt_pilot_db.py`, `backend/publish_manifest.py` (docstring only), `backend/tests/fixtures/business_catalog_fingerprint.txt`, `docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql`
- Modify: `backend/sql/migrations/0007_multi_tenant_user_training_sets/rehearse.sh` (NOT `0007/README.md`)
- Modify: `.github/workflows/schema-smoke.yml`, `.github/workflows/backend-tests.yml`

**Step 2.1 (RED):** Update/add AST & contract tests covering:
- `0008/forward.sql`: rejects pre-existing `public.users` or `public.refresh_tokens`, validates exact `0007` `public.user_training_sets` shape (`user_id`, `training_set_id`, `status`, `lease_id`, `leased_at`, `lease_expires_at`, `completed_at`, `updated_at`; 6 constraints; 3 indexes) & absence of `^usr_[0-9a-f]{32}$` rows, and creates exact Spec §2.1 tables/constraints/indexes without `IF NOT EXISTS`.
- `0008/rollback.sql`: locks `public.users` (`ACCESS EXCLUSIVE`), `public.refresh_tokens` (`ACCESS EXCLUSIVE`), `public.user_training_sets` (`SHARE ROW EXCLUSIVE`) in that exact order, rejects populated auth state unless `kline.rollback_confirm = 'ALLOW_DROP_POPULATED_AUTH_CORE'`, cleans managed `user_training_sets` rows first when confirmed, and drops `public.refresh_tokens`, `public.users` without `IF EXISTS`.
- `schema.sql`, `pilot_init.sh`, `qmt_pilot_db.py`, and `p6b-schema-shape-check.sql` match 7 business tables, 0 new sequences, and `CONTRACT_VERSION = "1.21"`.
- `test_backend_tests_workflow_runs_on_every_pr.py`: asserts `.github/workflows/backend-tests.yml` installs `-r requirements-test.txt` + `uvicorn==0.34.2` (matching `requirements-api.txt`).
- **RED command:** `(cd backend && ../.venv/bin/python -m pytest tests/test_migrations.py tests/test_schema.py tests/test_qmt_pilot_db.py tests/test_training_set_ddl_no_drift.py tests/test_backend_tests_workflow_runs_on_every_pr.py -q -rs)` (fails on unimplemented `0008`/snapshots/workflow changes).

**Step 2.2 (Implement DB & CI Artifacts):**
1. **`0008/forward.sql`**:
   - Target cleanliness fail-closed: abort (`RAISE EXCEPTION`) if `to_regclass('public.users') IS NOT NULL OR to_regclass('public.refresh_tokens') IS NOT NULL`.
   - Exact `0007` baseline preflight against `public.training_sets` and `public.user_training_sets` (8 exact columns/types/nullability/default with `completed_at` & `updated_at`, exact 6 constraints, exact 3 indexes) + fail-closed guard against existing `user_id ~ '^usr_[0-9a-f]{32}$'`.
   - Create `public.users` (PK `user_id` + `ck_users_user_id`, `ck_users_email_normalized`, `ck_users_password_hash_nonempty`, `ck_users_display_name_len`, `ck_users_status`, `uq_users_email_lower`) and `public.refresh_tokens` (PK `token_hash` + `ck_refresh_tokens_hash_hex`, FK `user_id REFERENCES public.users(user_id) ON DELETE CASCADE`, `ck_refresh_tokens_device_info_len`, `ck_refresh_tokens_time_order`, `ck_refresh_tokens_replaced_hash`, `ck_refresh_tokens_replaced_implies_revoked`, indexes `idx_refresh_tokens_user_id`, `idx_refresh_tokens_family_id`, `idx_refresh_tokens_expires_at WHERE revoked_at IS NULL`) strictly per Spec §2.1 without `IF NOT EXISTS`.
2. **`0008/rollback.sql`**:
   - Lock `public.users` (`ACCESS EXCLUSIVE MODE`), `public.refresh_tokens` (`ACCESS EXCLUSIVE MODE`), `public.user_training_sets` (`SHARE ROW EXCLUSIVE MODE`) in `users`-first order.
   - Count `public.users`, `public.refresh_tokens`, and `public.user_training_sets WHERE user_id ~ '^usr_[0-9a-f]{32}$'`; abort unless `kline.rollback_confirm = 'ALLOW_DROP_POPULATED_AUTH_CORE'`. Delete managed `user_training_sets` rows first when confirmed, then `DROP TABLE public.refresh_tokens; DROP TABLE public.users;` (no `IF EXISTS`).
3. **`0008/README.md`**: Document:
   - Pre-cutover issuer precondition: external `P0-2` issuers must never mint `sub` matching `\Ausr_[0-9a-f]{32}\Z`; migrate any legacy affected principals BEFORE running `0008/forward.sql`.
   - Rollback & cutover safety: stop ALL API traffic BEFORE executing `0008/rollback.sql`; exact lock modes (`users` & `refresh_tokens` `ACCESS EXCLUSIVE`, `user_training_sets` `SHARE ROW EXCLUSIVE`); `kline.rollback_confirm = 'ALLOW_DROP_POPULATED_AUTH_CORE'`; and mandatory downgrade safeguard (reopening traffic after rollback + `P0-2` code downgrade REQUIRES rotating `AUTH_JWT_SECRET` or deploying a targeted `P0-2` hotfix rejecting `\Ausr_[0-9a-f]{32}\Z`). Leave all frozen `WP-B5` deployment files untouched.
4. **`0008/rehearse.sh` (`chmod +x`)**: Rehearse against Docker `postgres:15.12` from `git show 9c6069c9:backend/sql/schema.sql`: `forward` -> catalog equivalence vs HEAD `schema.sql` -> pre-existing table fail-closed reject -> populated rollback fail-closed reject -> confirmed rollback cleaning managed `user_training_sets` -> `9c6069c9` P6b -> re-forward -> HEAD P6b + 7-table business catalog SHA256 parity + `--generate-snapshot`.
5. **7-table snapshots**: Update `schema.sql`, `pilot_init.sh`, `qmt_pilot_db.py` (`CONTRACT_VERSION = "1.21"`, `PILOT_REQUIRED_TABLES`, `PILOT_RESET_TABLES`, 7-table `_BUSINESS_CATALOG_FINGERPRINT_SQL`, regenerated `CANONICAL_BUSINESS_CATALOG_SHA256`), `publish_manifest.py` docstring, `business_catalog_fingerprint.txt`, `docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql`.
6. **`0007/rehearse.sh` & Workflows**:
   - Cohesively pin `0007/rehearse.sh` (`POST_0007_SHA="9c6069c9"`) across all 5 post-0007 inputs (incl. `--generate-snapshot`).
   - Update `.github/workflows/schema-smoke.yml`:
     - Add `backend/tests/auth_core_pg_integration.py` to `on.pull_request.paths`; `fetch-depth: 0` on git-history jobs.
     - Update fresh deploy assertions (5 -> 7 tables, HEAD P6b pass banner).
     - Pin both post-0007 P6b comparisons (lines 333 & 370) to `git show 9c6069c9:docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql`.
     - Add direct `0008` steps inside `postgres-runtime-smoke` against its existing `postgres:15` service: starting from a clean `9c6069c9` database, run `0008/forward.sql` -> insert managed `users` + `user_training_sets` rows -> assert unconfirmed `0008/rollback.sql` fails closed -> run confirmed rollback (`PGOPTIONS="-c kline.rollback_confirm=ALLOW_DROP_POPULATED_AUTH_CORE"`) -> verify `9c6069c9` P6b passes -> run `0008/forward.sql` again -> verify HEAD P6b passes.
     - Add dedicated `auth-core-pg-integration` job (`postgres:15.12` service, `psql -v ON_ERROR_STOP=1 -f backend/sql/schema.sql`, install `-r backend/requirements-test.txt` + `uvicorn==0.34.2` + `asyncpg==0.30.0`, run `python -m pytest backend/tests/auth_core_pg_integration.py -q -rs --junitxml=...` with explicit `tests > 0`, `skipped == 0`, `failures == 0`, `errors == 0` XML gate; keep `pilot-pg-integration` & `publish-compose-e2e` intact).
   - Update `.github/workflows/backend-tests.yml` `Install test deps` to install `-r requirements-test.txt` plus `uvicorn==0.34.2` (synced with `test_backend_tests_workflow_runs_on_every_pr.py`, leaving `requirements*.txt` untouched).

**Step 2.3 (GREEN):**
```bash
(cd backend && ../.venv/bin/python -m pytest tests/test_migrations.py tests/test_schema.py tests/test_qmt_pilot_db.py tests/test_training_set_ddl_no_drift.py tests/test_backend_tests_workflow_runs_on_every_pr.py -q -rs)
./backend/sql/migrations/0007_multi_tenant_user_training_sets/rehearse.sh
./backend/sql/migrations/0008_auth_core/rehearse.sh
```

---

## Task 3: Config, Bounded Scrypt Pool, Auth & Rate Limiter (`TDD`)

**Files:**
- Tests first: `backend/tests/test_scrypt_pool.py`, `backend/tests/test_auth_config_and_jwt.py`, `backend/tests/test_rate_limit_and_probes.py`
- Create: `backend/app/scrypt_pool.py`
- Modify: `backend/app/config.py`, `backend/app/auth.py`, `backend/app/rate_limit.py`

**Step 3.1 (RED):** Add failing tests in `test_scrypt_pool.py`, `test_auth_config_and_jwt.py`, and `test_rate_limit_and_probes.py` verifying:
- `scrypt` pool (`max_workers=2`, `max_inflight=4`): fail-fast `ScryptPoolSaturatedError` at capacity; synchronous removal from `collections.deque` + secret wipe + immediate capacity recovery on queued `CancelledError`; running worker retains active slot until `hashlib.scrypt` finishes and clears secrets in `finally:`; `shutdown()` drains active work and rejects subsequent submissions.
- `MANAGED_USER_ID_RE` (`\Ausr_[0-9a-f]{32}\Z`) rejects `DEFAULT_TENANT_ID` matching `usr_<32hex>` (`ConfigError`), permits non-hex `usr_legacy`, parses bounded `AUTH_ACCESS_TOKEN_TTL_SECONDS`, `AUTH_REFRESH_TOKEN_TTL_SECONDS`, `AUTH_DELETE_REAUTH_MAX_AGE_SECONDS` (`30..900`, default `300`), `AUTH_SCRYPT_MAX_*`, `AUTH_RATE_LIMIT_*`.
- Non-managed JWTs preserve verbatim `P0-2` behavior (`token_use` ignored, `auth_time` omitted, no DB check); managed JWTs require `token_use == "access"`, positive finite non-bool int `auth_time`, and `auth_time <= now + auth_jwt_leeway_seconds`; `AUTH_JWT_SECRET` rotation immediately invalidates previously minted `usr_*` tokens (`P0-2` downgrade safeguard).
- Bounded auth-IP and `(IP, normalized_email)` sliding-window rate limits operate independently of lease buckets and enforce bounded eviction.
- **RED command:** `(cd backend && ../.venv/bin/python -m pytest tests/test_scrypt_pool.py tests/test_auth_config_and_jwt.py tests/test_rate_limit_and_probes.py -q -rs)`

**Step 3.2 (Implement):**
1. **`config.py`**: `MANAGED_USER_ID_RE`, fail-closed `DEFAULT_TENANT_ID` check, auth/scrypt/rate-limit config fields & validators, secret masking in `__repr__`.
2. **`scrypt_pool.py`**: Custom fixed-worker daemon `threading.Thread` pool + bounded `collections.deque` under `threading.Condition`, `hashlib.scrypt(..., n=16384, r=8, p=1, dklen=32, maxmem=64*1024*1024)`, 16-byte `secrets.token_bytes`, `hmac.compare_digest`, dummy hash verification helper for unknown-email login timing symmetry.
3. **`auth.py`**: `is_managed_user_id`, `mint_access_token`, updated `TenantIdentity` (`auth_time: Optional[int]`), `resolve_tenant_identity`.
4. **`rate_limit.py`**: Bounded `check_auth_ip(ip)` and `check_auth_email(ip, normalized_email)` maps sharing `window_seconds` and `max_buckets`.

**Step 3.3 (GREEN):** `(cd backend && ../.venv/bin/python -m pytest tests/test_scrypt_pool.py tests/test_auth_config_and_jwt.py tests/test_rate_limit_and_probes.py -q -rs)`

---

## Task 4: Repositories (`auth_repo.py` & `lease_repo.py`) & Lock Ordering (`TDD`)

**Files:**
- Tests first: `backend/tests/test_auth_repo.py`, `backend/tests/test_multi_tenant_leases.py`
- Create: `backend/app/auth_repo.py`
- Modify: `backend/app/lease_repo.py`

**Step 4.1 (RED):** Add failing repository tests covering:
- Atomic `create_user_with_refresh_token` rollback when refresh insert fails; lowercase email uniqueness -> `EmailAlreadyRegisteredError`.
- Login/session minting (`create_refresh_token`) acquires active `SELECT status FROM public.users WHERE user_id = $1 FOR KEY SHARE` before inserting `public.refresh_tokens` (rejects missing/disabled user cleanly).
- `rotate_refresh_token`: pre-tx lookup (`user_id, family_id`), `users (FOR KEY SHARE)` -> `rtfam:` advisory lock -> re-read target row (`FOR UPDATE`, verifying `user_id`/`family_id` match), **reuse check BEFORE expiry/status** revoking entire `family_id` and returning `REUSE_DETECTED` cleanly (committed), and **explicitly preserving `auth_time`, `family_id`, and `expires_at`** on valid rotation.
- `revoke_refresh_family_by_token_hash`: same pre-tx lookup + `users (FOR KEY SHARE)` -> `rtfam:` lock -> post-lock row re-read verifying `user_id`/`family_id` match before revoking family (idempotent when missing or already revoked).
- `delete_account_atomic`: locks `SELECT status FROM public.users WHERE user_id = $1 FOR UPDATE` first; if missing (concurrent double-delete loser) or `status != 'active'` (intervening disable), exits cleanly returning `False` BEFORE acquiring `uts:` or touching `public.user_training_sets`; otherwise deletes tenant rows + user row (`== 1`).
- Managed-user `lease_repo` (`reserve_meta`, `confirm`, `authorize_download`) enforces `users` liveness (`FOR KEY SHARE`) BEFORE `uts:` advisory lock; `rollback_expired` uses `FOR UPDATE SKIP LOCKED ORDER BY user_id, training_set_id`.
- **RED command:** `(cd backend && ../.venv/bin/python -m pytest tests/test_auth_repo.py tests/test_multi_tenant_leases.py -q -rs)`

**Step 4.2 (Implement):** Implement `auth_repo.py` (`AuthRepository`, `InMemoryAuthRepository`, `AsyncpgAuthRepository`) and update `lease_repo.py`.

**Step 4.3 (GREEN):** `(cd backend && ../.venv/bin/python -m pytest tests/test_auth_repo.py tests/test_multi_tenant_leases.py -q -rs)`

---

## Task 5: HTTP Routes, ASGI 64 KiB Body Cap, `main.py` & OpenAPI `1.6` (`TDD`)

**Files:**
- Tests first: `backend/tests/test_auth_core.py`, `backend/tests/test_openapi.py`, `backend/tests/test_routes.py`, `backend/tests/test_health.py`, `backend/tests/test_api_routes_hardening.py`, `backend/tests/auth_core_pg_integration.py` (created now after Task 2 schema & Task 4 repos exist, driving `app.main:app` without top-level `auth_routes` import so RED fails on missing endpoint/liveness behavior rather than import/setup errors)
- Create: `backend/app/auth_routes.py`
- Modify: `backend/app/routes.py`, `backend/app/main.py`, `backend/openapi.yaml`

**Step 5.1 (RED):** Add failing API, middleware & OpenAPI tests verifying:
- `POST /auth/register`, `POST /auth/login` (incl. dummy `scrypt` on unknown email + active-user lock before refresh insert), `POST /auth/refresh` (preserving `auth_time`/`family_id`/`expires_at`), `POST /auth/logout` (`204`), `GET /auth/me`, bodyless `DELETE /auth/account` (`X-Confirm-Account-Deletion` optional at FastAPI signature so Bearer `401` wins over missing/wrong header `422`; age check **`now - auth_time > AUTH_DELETE_REAUTH_MAX_AGE_SECONDS`** -> `403 reauth_required`; `now - auth_time == max_age` succeeds; future `auth_time > now + leeway` -> `401`; concurrent double-delete & intervening disable -> `401`).
- All auth JSON responses set `Cache-Control: no-store` and `Pragma: no-cache`; `scrypt` saturation sets `503 {"error": "service_unavailable"}` + `Retry-After: 1`; `AUTH_JWT_SECRET=None` fails closed `503` on register/login/refresh before `scrypt`/DB.
- `/readyz` remains an unauthenticated schema + storage probe (`200` when 3 tables `user_training_sets`, `users`, `refresh_tokens` exist + storage ready, `503` if any table missing); deleted/disabled managed users immediately fail `401` (or `503` on DB outage) on `/auth/me`, `DELETE /auth/account`, `/training-sets/meta` POST/GET, `/training-set/{id}/download`, and `/training-set/{id}/confirm`.
- `legacy_compat`, `ALLOW_LEGACY_GET_META=true`, and non-managed `sub` JWTs preserved.
- Error precedence `429 > 413 > 404/405/422` (ASGITransport synthetic malformed `Content-Length` -> `422` + **real local TCP `uvicorn` HTTP/1.1 test** sending valid `Content-Length > 64 KiB` and chunked `> 64 KiB` to body, `GET /auth/me`, and `/auth/unknown` -> clean `413`).
- `openapi.yaml` (`info.version: "1.6"`, OpenAPI `3.0.3` valid): bodyless `DELETE /auth/account` with `required: true` header `X-Confirm-Account-Deletion`; `503 service_unavailable` documented on `/training-sets/meta` POST & GET, `/training-set/{id}/download`, `/training-set/{id}/confirm`, `/auth/me`, `/auth/account`, and `/auth/{register,login,refresh,logout}`; `413` on all 6 `/auth/*` routes; exact `ErrorResponse.error` enum incl. `reauth_required`.
- Create `backend/tests/auth_core_pg_integration.py` (non-`test_*.py` filename; uses `app.main:app`, `app.config`, `app.auth`, `app.auth_repo`, and `app.lease_repo` without importing `app.auth_routes` at module import time) covering all Spec §5 live PG 15.12 cases:
  - Seed managed users & leases directly via `AsyncpgAuthRepository`/`AsyncpgLeaseRepository` or SQL helpers inside managed-user liveness & `DELETE` race tests so those tests reach `/training-sets/*` and fail on missing `401` enforcement rather than failing during `/auth/register` setup.
  - Auth route flow tests (register/login/reserve/download/confirm, concurrent refresh rotation vs replay vs logout `401`, bounded `scrypt` saturation `503 Retry-After: 1` & cancel recovery, atomic `DELETE /auth/account` cross-tenant/concurrency/deadlock tests, `legacy_compat` non-regression).
- **RED commands (expect behavioral assertion failures with `0 skipped` and `0 collection/setup errors`):**
```bash
set -euo pipefail
(cd backend && ../.venv/bin/python -m pytest tests/test_auth_core.py tests/test_openapi.py tests/test_routes.py tests/test_health.py tests/test_api_routes_hardening.py -q -rs) || true
RED_XML=$(mktemp)
PG_CID=$(docker run -d --rm -p 15432:5432 -e POSTGRES_USER=postgres -e POSTGRES_PASSWORD=auth_int -e POSTGRES_DB=kt_auth_int postgres:15.12)
cleanup_red() {
  python3 -c 'import subprocess, sys; subprocess.run(["docker", "rm", "-f", sys.argv[1]], timeout=15, check=False, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)' "$PG_CID" \
    || echo "WARN: bounded docker rm -f failed/timed out for $PG_CID" >&2
  rm -f "$RED_XML"
}
trap cleanup_red EXIT
python3 - "$PG_CID" <<'PY'
import subprocess, sys, time
cid = sys.argv[1]
deadline = time.monotonic() + 45.0
while True:
    rem = deadline - time.monotonic()
    if rem <= 0:
        print("FAIL: isolated PG 15.12 TCP readiness deadline exceeded", file=sys.stderr)
        sys.exit(1)
    cmd = [
        "docker", "exec", cid, "env", "PGPASSWORD=auth_int",
        "PGCONNECT_TIMEOUT=2", "PGOPTIONS=-c statement_timeout=2000",
        "psql", "-h", "127.0.0.1", "-p", "5432", "-U", "postgres", "-d", "kt_auth_int", "-tAc", "SELECT 1",
    ]
    try:
        proc = subprocess.run(cmd, timeout=min(4.0, rem), stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        if proc.returncode == 0 and time.monotonic() <= deadline:
            sys.exit(0)
    except subprocess.TimeoutExpired:
        pass
    rem_after = deadline - time.monotonic()
    if rem_after <= 0:
        print("FAIL: isolated PG 15.12 TCP readiness deadline exceeded", file=sys.stderr)
        sys.exit(1)
    time.sleep(min(1.0, rem_after))
PY
docker exec -i "$PG_CID" env PGPASSWORD=auth_int PGCONNECT_TIMEOUT=5 PGOPTIONS="-c statement_timeout=10000" psql -h 127.0.0.1 -p 5432 -v ON_ERROR_STOP=1 -U postgres -d kt_auth_int < backend/sql/schema.sql
rc=0
(
  cd backend
  export DATABASE_URL="postgresql://postgres:auth_int@127.0.0.1:15432/kt_auth_int"
  ../.venv/bin/python -m pytest tests/auth_core_pg_integration.py -q -rs --junitxml="$RED_XML"
) || rc=$?
[ "$rc" -eq 1 ] || { echo "FAIL: expected pytest exit code 1 for RED failures, got $rc" >&2; exit 1; }
[ -s "$RED_XML" ] || { echo "FAIL: RED JUnit XML missing or empty: $RED_XML" >&2; exit 1; }
python3 - "$RED_XML" <<'PY'
import sys, xml.etree.ElementTree as ET
root = ET.parse(sys.argv[1]).getroot()
total = lambda a: sum(int(s.get(a, 0)) for s in root.iter("testsuite"))
assert total("tests") > 0 and total("skipped") == 0 and total("errors") == 0 and total("failures") > 0
print(f"OK (RED): tests={total('tests')} failures={total('failures')} skipped=0 errors=0")
PY
```

**Step 5.2 (Implement):** Build `auth_routes.py`, update `routes.py`, `main.py` (`version="1.6"`, `rate_limit_middleware` outer -> `AuthBodyLimitMiddleware` inner, 3-table `/readyz` & lifespan check, `scrypt_pool.shutdown()` in `finally:`), and `openapi.yaml`.

**Step 5.3 (GREEN):** `(cd backend && ../.venv/bin/python -m pytest tests/test_auth_core.py tests/test_openapi.py tests/test_routes.py tests/test_health.py tests/test_api_routes_hardening.py -q -rs)`

---

## Task 6: Local Compose, `.env.example`, M0.1 Solution B & Contract Tests (`TDD`)

**Files:**
- Tests first: `backend/tests/test_compose_deployment.py`, `backend/tests/test_env_example_coverage.py`, `backend/tests/test_frozen_contract_texts.py`, `backend/tests/test_publish_bundle.py`, `backend/tests/test_qmt_pilot_db.py`
- Modify: `backend/docker-compose.yml`, `backend/.env.example`
- Modify: `docs/governance/m01-schema-versioning-contract.md`, `kline_trainer_modules_v1.4.md`
- Modify **ONLY the 7 allowlisted iOS files** (`"1.20" -> "1.21"` + `0008_auth_core` in `M01MatrixSyncGuardTests.swift`):
  1. `ios/Contracts/Sources/KlineTrainerContracts/Models/Models.swift`
  2. `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/CycleFibTimeRulerIntegrationTests.swift`
  3. `ios/Contracts/Tests/KlineTrainerContractsTests/ModelsTests.swift`
  4. `ios/Contracts/Tests/KlineTrainerContractsTests/Render/RenderStateBuilderTests.swift`
  5. `ios/Contracts/Tests/KlineTrainerPersistenceTests/GoldenWavePersistenceRoundtripTests.swift`
  6. `ios/Contracts/Tests/KlineTrainerPersistenceTests/M01MatrixSyncGuardTests.swift`
  7. `ios/Contracts/Tests/KlineTrainerPersistenceTests/PolylinePersistenceRoundtripTests.swift`

**Step 6.1 (RED):** Add Compose tests in `test_compose_deployment.py` asserting `db` has NO `env_file` (explicit `POSTGRES_*` only), `api` explicitly forwards all approved `AUTH_*` vars including exact mapping `AUTH_DELETE_REAUTH_MAX_AGE_SECONDS: ${AUTH_DELETE_REAUTH_MAX_AGE_SECONDS:-300}` (asserting both default `"300"` and host/env override `"45"`), plus update contract/env tests for `"1.21"` and new `AUTH_*` keys.
- **RED command:** `(cd backend && ../.venv/bin/python -m pytest tests/test_compose_deployment.py tests/test_env_example_coverage.py tests/test_frozen_contract_texts.py tests/test_publish_bundle.py tests/test_qmt_pilot_db.py -q -rs)`

**Step 6.2 (Implement):**
- `backend/docker-compose.yml`: remove `env_file: [.env]` on `db`; forward `AUTH_JWT_SECRET: ${AUTH_JWT_SECRET:-}`, `AUTH_JWT_ISSUER: ${AUTH_JWT_ISSUER:-}`, `AUTH_JWT_AUDIENCE: ${AUTH_JWT_AUDIENCE:-}`, `AUTH_JWT_LEEWAY_SECONDS: ${AUTH_JWT_LEEWAY_SECONDS:-30}`, `AUTH_ACCESS_TOKEN_TTL_SECONDS: ${AUTH_ACCESS_TOKEN_TTL_SECONDS:-900}`, `AUTH_REFRESH_TOKEN_TTL_SECONDS: ${AUTH_REFRESH_TOKEN_TTL_SECONDS:-2592000}`, `AUTH_DELETE_REAUTH_MAX_AGE_SECONDS: ${AUTH_DELETE_REAUTH_MAX_AGE_SECONDS:-300}`, `AUTH_SCRYPT_MAX_WORKERS: ${AUTH_SCRYPT_MAX_WORKERS:-2}`, `AUTH_SCRYPT_MAX_INFLIGHT: ${AUTH_SCRYPT_MAX_INFLIGHT:-8}`, `AUTH_RATE_LIMIT_IP_MAX_REQUESTS: ${AUTH_RATE_LIMIT_IP_MAX_REQUESTS:-20}`, `AUTH_RATE_LIMIT_EMAIL_MAX_REQUESTS: ${AUTH_RATE_LIMIT_EMAIL_MAX_REQUESTS:-10}` on `api`. Leave `backend/docker-compose.prod.yml` untouched.
- Document all `AUTH_*` vars in `backend/.env.example` and apply M0.1 Solution B `"1.20" -> "1.21"` across docs & strictly the 7 allowlisted iOS files.

**Step 6.3 (GREEN):**
```bash
(cd backend && ../.venv/bin/python -m pytest tests/ -q -rs)
(cd ios/Contracts && swift test)
```

---

## Task 7: Live PostgreSQL 15.12 Concurrency Suite GREEN Verification (`auth_core_pg_integration.py` & `pilot_pg_integration.py`)

**Target:** `backend/tests/auth_core_pg_integration.py` (created and proven failing on missing route/liveness behavior in Task 5 Step 5.1 RED; non-`test_*.py` filename so default unit pytest collects 0 PG tests).
**Exact test cases (`auth_core_pg_integration.py`):**
1. Register -> login -> reserve -> download -> confirm end-to-end persistence.
2. Concurrent refresh rotation vs old-token replay vs logout: committed family revocation (`401`) on replay with zero deadlocks.
3. Bounded `scrypt` saturation (`503 Retry-After: 1`) + queued cancel capacity recovery against live PG.
4. Atomic `DELETE /auth/account`: cross-tenant isolation (`public.training_sets` and other users' `user_training_sets` untouched), concurrent double-delete (`204` + `401`, zero `500`), intervening account disable before `FOR UPDATE` (`401`, zero `user_training_sets` deleted), concurrent `DELETE` vs `reserve_meta`/`confirm`/`rollback_expired` (zero `40P01` deadlocks), immediate `401` on previously minted Access Token.
5. `legacy_compat` non-regression on live PG.

**Executable verification recipe (run both auth and pilot suites in isolated PG 15.12 container; fails fast on TCP timeout):**
```bash
set -euo pipefail
AUTH_XML=$(mktemp)
PILOT_XML=$(mktemp)
PG_CID=$(docker run -d --rm -p 15432:5432 -e POSTGRES_USER=postgres -e POSTGRES_PASSWORD=auth_int -e POSTGRES_DB=kt_auth_int postgres:15.12)
cleanup() {
  python3 -c 'import subprocess, sys; subprocess.run(["docker", "rm", "-f", sys.argv[1]], timeout=15, check=False, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)' "$PG_CID" \
    || echo "WARN: bounded docker rm -f failed/timed out for $PG_CID" >&2
  rm -f "$AUTH_XML" "$PILOT_XML"
}
trap cleanup EXIT
python3 - "$PG_CID" <<'PY'
import subprocess, sys, time
cid = sys.argv[1]
deadline = time.monotonic() + 45.0
while True:
    rem = deadline - time.monotonic()
    if rem <= 0:
        print("FAIL: isolated PG 15.12 TCP readiness deadline exceeded", file=sys.stderr)
        sys.exit(1)
    cmd = [
        "docker", "exec", cid, "env", "PGPASSWORD=auth_int",
        "PGCONNECT_TIMEOUT=2", "PGOPTIONS=-c statement_timeout=2000",
        "psql", "-h", "127.0.0.1", "-p", "5432", "-U", "postgres", "-d", "kt_auth_int", "-tAc", "SELECT 1",
    ]
    try:
        proc = subprocess.run(cmd, timeout=min(4.0, rem), stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        if proc.returncode == 0 and time.monotonic() <= deadline:
            sys.exit(0)
    except subprocess.TimeoutExpired:
        pass
    rem_after = deadline - time.monotonic()
    if rem_after <= 0:
        print("FAIL: isolated PG 15.12 TCP readiness deadline exceeded", file=sys.stderr)
        sys.exit(1)
    time.sleep(min(1.0, rem_after))
PY
docker exec -i "$PG_CID" env PGPASSWORD=auth_int PGCONNECT_TIMEOUT=5 PGOPTIONS="-c statement_timeout=10000" psql -h 127.0.0.1 -p 5432 -v ON_ERROR_STOP=1 -U postgres -d kt_auth_int < backend/sql/schema.sql
(
  cd backend
  export DATABASE_URL="postgresql://postgres:auth_int@127.0.0.1:15432/kt_auth_int"
  ../.venv/bin/python -m pytest tests/auth_core_pg_integration.py -q -rs --junitxml="$AUTH_XML"
  ../.venv/bin/python -m pytest tests/pilot_pg_integration.py -q -rs --junitxml="$PILOT_XML"
)
python3 - "$AUTH_XML" "$PILOT_XML" <<'PY'
import sys, xml.etree.ElementTree as ET
for xml_path in sys.argv[1:]:
    root = ET.parse(xml_path).getroot()
    total = lambda a: sum(int(s.get(a, 0)) for s in root.iter("testsuite"))
    tests = total("tests")
    assert tests > 0 and total("skipped") == 0 and total("failures") == 0 and total("errors") == 0, f"Gate failed for {xml_path}"
print("OK: 0 skipped / 0 failed / 0 errored for both PG integration suites")
PY
```

---

## Task 8: Isolated Local Compose Auth Smoke, Final Commit, Verification, L3 Pre-PR Review & PR

1. **Isolated Local Compose Auth Smoke Recipe** (dedicated Compose project `-p wp_b1_smoke`, temp `--env-file` & `trap ... EXIT` so repo `kline-trainer` volumes are never touched):
```bash
set -euo pipefail
SMOKE_ENV=$(mktemp)
cleanup_compose() {
  python3 -c 'import subprocess, sys; subprocess.run(["docker", "compose", "-p", "wp_b1_smoke", "--env-file", sys.argv[1], "-f", "backend/docker-compose.yml", "down", "-v"], timeout=30, check=False, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)' "$SMOKE_ENV" \
    || echo "WARN: bounded docker compose down -v failed/timed out" >&2
  rm -f "$SMOKE_ENV"
}
trap cleanup_compose EXIT
cat > "$SMOKE_ENV" <<'EOF'
POSTGRES_USER=kline
POSTGRES_PASSWORD=smoke_pg_password_123
POSTGRES_DB=kline_trainer
AUTH_JWT_SECRET=smoke_jwt_secret_must_be_at_least_32_bytes_long
AUTH_DELETE_REAUTH_MAX_AGE_SECONDS=45
TRAINING_SETS_DIR=./sample_training_sets
EOF
docker compose -p wp_b1_smoke --env-file "$SMOKE_ENV" -f backend/docker-compose.yml up -d db
python3 - "$SMOKE_ENV" <<'PY'
import subprocess, sys, time
smoke_env = sys.argv[1]
deadline = time.monotonic() + 45.0
while True:
    rem = deadline - time.monotonic()
    if rem <= 0:
        print("FAIL: Compose db TCP readiness deadline exceeded", file=sys.stderr)
        sys.exit(1)
    cmd = [
        "docker", "compose", "-p", "wp_b1_smoke", "--env-file", smoke_env,
        "-f", "backend/docker-compose.yml", "exec", "-T", "db",
        "env", "PGPASSWORD=smoke_pg_password_123", "PGCONNECT_TIMEOUT=2", "PGOPTIONS=-c statement_timeout=2000",
        "psql", "-h", "127.0.0.1", "-p", "5432", "-U", "kline", "-d", "kline_trainer", "-tAc", "SELECT 1",
    ]
    try:
        proc = subprocess.run(cmd, timeout=min(4.0, rem), stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        if proc.returncode == 0 and time.monotonic() <= deadline:
            sys.exit(0)
    except subprocess.TimeoutExpired:
        pass
    rem_after = deadline - time.monotonic()
    if rem_after <= 0:
        print("FAIL: Compose db TCP readiness deadline exceeded", file=sys.stderr)
        sys.exit(1)
    time.sleep(min(1.0, rem_after))
PY
docker compose -p wp_b1_smoke --env-file "$SMOKE_ENV" -f backend/docker-compose.yml exec -T db env PGPASSWORD=smoke_pg_password_123 PGCONNECT_TIMEOUT=5 PGOPTIONS="-c statement_timeout=10000" psql -h 127.0.0.1 -p 5432 -v ON_ERROR_STOP=1 -U kline -d kline_trainer < backend/sql/schema.sql
docker compose -p wp_b1_smoke --env-file "$SMOKE_ENV" -f backend/docker-compose.yml up -d --build api
python3 - <<'PY'
import subprocess, sys, time
deadline = time.monotonic() + 45.0
probe_code = (
    "import sys, urllib.request; "
    "r = urllib.request.urlopen('http://127.0.0.1:8010/readyz', timeout=2.0); "
    "sys.exit(0 if r.status == 200 else 1)"
)
while True:
    rem = deadline - time.monotonic()
    if rem <= 0:
        print("FAIL: Compose api /readyz deadline exceeded", file=sys.stderr)
        sys.exit(1)
    try:
        proc = subprocess.run(
            [sys.executable, "-c", probe_code],
            timeout=min(3.0, rem),
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        if proc.returncode == 0 and time.monotonic() <= deadline:
            sys.exit(0)
    except subprocess.TimeoutExpired:
        pass
    rem_after = deadline - time.monotonic()
    if rem_after <= 0:
        print("FAIL: Compose api /readyz deadline exceeded", file=sys.stderr)
        sys.exit(1)
    time.sleep(min(1.0, rem_after))
PY
# Verify container received AUTH_DELETE_REAUTH_MAX_AGE_SECONDS=45, GET /readyz == 200,
# POST /auth/register (201 + Cache-Control: no-store), POST /auth/login (200),
# POST /training-sets/meta with Bearer (200), POST /auth/refresh (200),
# replay old refresh (401), DELETE /auth/account with X-Confirm-Account-Deletion: DELETE (204),
# old Access Token on GET /auth/me & POST /training-sets/meta (401).
```
2. **Stage & Commit cleanly** on `feat/wp-b1-auth-core` (keeping `.agc/` and `.venv/` untracked).
3. **Final Verification Against Committed `HEAD`**:
   - `(cd backend && ../.venv/bin/python -m pytest tests/ -q -rs)` (`0 failed`, Mac-only Linux watchdog skips expected locally; `0 skipped` in Linux CI)
   - `(cd ios/Contracts && swift test)`
   - `./backend/sql/migrations/0007_multi_tenant_user_training_sets/rehearse.sh`
   - `./backend/sql/migrations/0008_auth_core/rehearse.sh`
   - Task 7 live PG 15.12 suites + Task 8 Step 1 isolated Compose smoke
   - `./scripts/quality-check.sh --incremental --python --shell --base origin/main --head HEAD --enforce-mode observe`
   - `git diff --name-only origin/main HEAD` boundary check (0 forbidden `WP-B2`/`WP-B3`/`WP-B4`/`WP-B5` files, 0 `requirements*.txt` edits, `<= 7` allowlisted iOS files).
4. **Independent L3 Pre-PR Review** (`openai-codex/gpt-6.2-sol`, `high`) pinned to the exact final commit SHA `HEAD`:
   - Keep **pushed `HEAD` == L3 Pre-PR reviewed commit SHA**: either record the Pre-PR review verdict in untracked `.agc/` + the PR description without creating an unreviewed post-review commit, OR if `docs/superpowers/state/wp-b1-auth-core-state.md` is updated & committed after review, re-verify/re-run Pre-PR Review on that final commit SHA so pushed `HEAD` is never unreviewed.
5. **Open PR & Check CI**: Push `feat/wp-b1-auth-core`, open PR via `gh pr create` with the mandatory `WP-B5` disclaimer, pre-`WP-B5` `9c6069c9` release-source notice, L3 review record, and non-programmer Chinese acceptance checklist (re-login + `X-Confirm-Account-Deletion: DELETE`), verify `gh pr checks`, and **STOP waiting for user merge confirmation**.
